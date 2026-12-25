import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import '../hive_test_box.dart';
import 'package:shaddai_reader/core/backend/models.dart';
import 'package:shaddai_reader/core/backend/reader_backend.dart';
import 'package:shaddai_reader/core/downloads/download_manager.dart';
import 'package:shaddai_reader/core/downloads/download_models.dart';
import 'package:shaddai_reader/core/downloads/download_store.dart';

class _FakeBackend implements ReaderBackend {
  final Map<String, int> fetchCalls = {};
  final Duration delay;
  final String id;

  /// Page counts `getBook` reports - for sources that only learn a
  /// chapter's length when it is opened.
  final Map<String, int> bookPages;

  /// Chapters whose pages never load (a source that is down).
  final Set<String> failing;

  _FakeBackend(
      {this.delay = Duration.zero,
      this.id = 'srv',
      this.bookPages = const {},
      this.failing = const {}}) {
    _backends.add(this);
  }

  /// tearDown releases slow fetches at once, so none finishes after the
  /// test and writes into the next test's storage.
  final _released = Completer<void>();
  void release() {
    if (!_released.isCompleted) _released.complete();
  }

  int _inFlight = 0;

  /// Most page fetches that were running at the same moment.
  int maxInFlight = 0;

  @override
  Future<Uint8List> fetchPage(String bookId, int pageIndex) async {
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    try {
      if (delay > Duration.zero) {
        await Future.any([Future<void>.delayed(delay), _released.future]);
      }
    } finally {
      _inFlight--;
    }
    fetchCalls['${bookId}_$pageIndex'] =
        (fetchCalls['${bookId}_$pageIndex'] ?? 0) + 1;
    if (failing.contains(bookId)) throw Exception('503');
    return Uint8List.fromList([pageIndex]);
  }

  @override
  ServerConfig get config => ServerConfig(
      id: id, name: 't', type: ServerType.komga, baseUrl: 'http://x', username: 'u');
  @override
  Future<void> authenticate() => throw UnimplementedError();
  @override
  Future<List<Library>> listLibraries() => throw UnimplementedError();
  @override
  Future<PagedResult<Series>> listSeries({
    String? libraryId,
    int page = 0,
    int size = 20,
    SeriesSort sort = SeriesSort.title,
    SortDirection direction = SortDirection.asc,
    bool unreadOnly = false,
    String? search,
  }) =>
      throw UnimplementedError();
  @override
  Future<Series> getSeries(String id) => throw UnimplementedError();
  @override
  Future<List<Book>> listBooks(String seriesId) => throw UnimplementedError();
  @override
  Future<Book> getBook(String id) async => Book(
        id: id,
        seriesId: 's',
        title: id,
        number: '1',
        pageCount: bookPages[id] ?? 0,
        completed: false,
      );
  @override
  Future<Uri> pageUri(String bookId, int pageIndex) =>
      throw UnimplementedError();
  @override
  Future<void> updateProgress(String bookId,
          {required int page, bool completed = false}) =>
      throw UnimplementedError();
  @override
  Future<List<Series>> continueReading() => throw UnimplementedError();
  @override
  Future<List<Book>> recentlyAdded() => throw UnimplementedError();
  @override
  Future<List<Collection>> listCollections() => throw UnimplementedError();
  @override
  Future<List<ReadList>> listReadLists() => throw UnimplementedError();
  @override
  String thumbnailUrlForSeries(String seriesId) => throw UnimplementedError();
  @override
  String thumbnailUrlForBook(String bookId) => throw UnimplementedError();
  @override
  Map<String, String> get imageHeaders => throw UnimplementedError();
}

final _backends = <_FakeBackend>[];
final _managers = <DownloadManager>[];
DownloadManager _track(DownloadManager m) {
  _managers.add(m);
  return m;
}

Future<void> _waitUntil(bool Function() condition,
    {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  setUp(() async => await setUpTestHive());
  // Each download still runs a last queue check after it reports done, and
  // slow fakes keep fetching after a test ends: stop everything and wait
  // before closing storage, or it fails whichever test runs next.
  tearDown(() async {
    for (final b in _backends) {
      b.release();
    }
    for (final m in _managers) {
      for (final t in m.store.listTasks()) {
        await m.pause(t.bookId);
      }
      await m.idle;
    }
    _backends.clear();
    _managers.clear();
    await tearDownTestHive();
  });

  group('backup source fallback', () {
    Future<DownloadStore> openStore() async {
      final store = DownloadStore();
      await store.init();
      return store;
    }

    Future<void> enqueue(DownloadManager m, _FakeBackend b) => m.enqueueBook(b,
        bookId: 'main', seriesId: 's', seriesTitle: 'S', title: 'Ch 1', totalPages: 3);

    test('a chapter whose source fails downloads from the backup copy', () async {
      final store = await openStore();
      final backend = _FakeBackend(failing: {'main'});
      final manager = _track(DownloadManager(
        store: store,
        findFallback: (_, id) async =>
            id == 'main' ? (bookId: 'backup', pageCount: 2) : null,
      ));
      await enqueue(manager, backend);
      await _waitUntil(() => store.getTask('main')?.state == DownloadState.done);

      final task = store.getTask('main')!;
      expect(task.sourceBookId, 'backup');
      expect(task.totalPages, 2);
      // Under the copy's own id, so an online read of the main chapter
      // never mixes in another source's pages.
      expect(store.hasPage('backup', 0) && store.hasPage('backup', 1), isTrue);
      expect(store.hasPage('main', 0), isFalse);
      expect(store.sizeForSeries('s'), greaterThan(0));

      await manager.cancel('main');
      expect(store.hasPage('backup', 0), isFalse);
    });

    test('without a backup the download still fails', () async {
      final store = await openStore();
      final manager = _track(DownloadManager(store: store, findFallback: (_, _) async => null));
      await enqueue(manager, _FakeBackend(failing: {'main'}));
      await _waitUntil(() => store.getTask('main')?.state == DownloadState.failed);
      expect(store.getTask('main')!.sourceBookId, isNull);
    });

    test('a backup that fails too fails the download, tried only once', () async {
      final store = await openStore();
      var asked = 0;
      final manager = _track(DownloadManager(
        store: store,
        findFallback: (_, _) async {
          asked++;
          return (bookId: 'backup', pageCount: 2);
        },
      ));
      await enqueue(manager, _FakeBackend(failing: {'main', 'backup'}));
      await _waitUntil(() => store.getTask('main')?.state == DownloadState.failed);
      expect(asked, 1);
    });
  });

  test('enqueueBook downloads every page and ends in state done', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend();

    await manager.enqueueBook(
      backend,
      bookId: 'b1',
      seriesId: 's1',
      seriesTitle: 'Series One',
      title: 'Book 1',
      totalPages: 5,
    );

    await _waitUntil(
        () => store.getTask('b1')?.state == DownloadState.done);

    final task = store.getTask('b1')!;
    expect(task.downloadedPages, 5);
    for (var i = 0; i < 5; i++) {
      expect(store.hasPage('b1', i), true);
    }
  });

  test('a chapter read to the end is deleted only when asked for, and only if finished',
      () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    Future<void> add(String id, DownloadState state) async {
      await store.saveTask(DownloadTask(bookId: id, seriesId: 's', seriesTitle: 'S',
          title: id, totalPages: 1, downloadedPages: 1, state: state));
      await store.putPage(id, 0, Uint8List.fromList([1]));
    }

    await add('read', DownloadState.done);
    await add('partial', DownloadState.paused);
    await add('other', DownloadState.done);

    await manager.finishedReading('read');
    expect(store.hasPage('read', 0), true, reason: 'off by default');

    await store.setDeleteAfterReading(true);
    await manager.finishedReading('read');
    await manager.finishedReading('partial');
    await manager.finishedReading('never downloaded');
    expect(store.getTask('read'), isNull);
    expect(store.hasPage('read', 0), false);
    expect(store.hasPage('partial', 0), true);
    expect(store.hasPage('other', 0), true);
  });

  test('pause stops mid-download; resume finishes it', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend(delay: const Duration(milliseconds: 20));

    await manager.enqueueBook(
      backend,
      bookId: 'b2',
      seriesId: 's1',
      seriesTitle: 'Series One',
      title: 'Book 2',
      totalPages: 20,
    );
    // Let it actually start running before pausing, so this doesn't race
    // the pump loop's own "is this task still queued" check.
    await _waitUntil(() => store.getTask('b2')?.state == DownloadState.running);
    await manager.pause('b2');

    await _waitUntil(() {
      final t = store.getTask('b2');
      return t != null &&
          (t.state == DownloadState.paused || t.state == DownloadState.done);
    });

    final paused = store.getTask('b2')!;
    if (paused.state == DownloadState.paused) {
      expect(paused.downloadedPages, lessThan(20));
    }

    await manager.resume('b2', backend);
    await _waitUntil(
        () => store.getTask('b2')?.state == DownloadState.done);
    expect(store.getTask('b2')!.downloadedPages, 20);
  });

  group('stopping a chapter while its pages are loading', () {
    Future<(DownloadStore, DownloadManager)> startSlow(String id) async {
      final store = DownloadStore();
      await store.init();
      final manager = _track(DownloadManager(store: store));
      final backend = _FakeBackend(delay: const Duration(milliseconds: 60));
      await manager.enqueueBook(backend,
          bookId: id, seriesId: 's', seriesTitle: 'S', title: id, totalPages: 40);
      await _waitUntil(() => (store.getTask(id)?.downloadedPages ?? 0) > 0);
      return (store, manager);
    }

    test('pause sticks once the pages in flight arrive', () async {
      final (store, manager) = await startSlow('p');
      await manager.pause('p');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(store.getTask('p')!.state, DownloadState.paused);
      expect(store.getTask('p')!.downloadedPages, lessThan(40));
    });

    test('remove sticks, and leaves no pages behind', () async {
      final (store, manager) = await startSlow('r');
      await manager.cancel('r');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await manager.idle;
      expect(store.getTask('r'), isNull);
      for (var i = 0; i < 40; i++) {
        expect(store.hasPage('r', i), isFalse, reason: 'page $i');
      }
    });
  });

  test('a chapter fetches several pages at once', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend(delay: const Duration(milliseconds: 20));
    await manager.enqueueBook(backend,
        bookId: 'fast', seriesId: 's', seriesTitle: 'S', title: 'f', totalPages: 12);
    await _waitUntil(() => store.getTask('fast')?.state == DownloadState.done);
    expect(backend.maxInFlight, greaterThan(1));
    expect(backend.maxInFlight, lessThanOrEqualTo(DownloadManager.pagesAtOnce));
    for (var i = 0; i < 12; i++) {
      expect(store.hasPage('fast', i), isTrue);
    }
  });

  test('cancel removes the task and its downloaded pages', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend();

    await manager.enqueueBook(
      backend,
      bookId: 'b3',
      seriesId: 's1',
      seriesTitle: 'Series One',
      title: 'Book 3',
      totalPages: 3,
    );
    await _waitUntil(
        () => store.getTask('b3')?.state == DownloadState.done);

    await manager.cancel('b3');

    expect(store.getTask('b3'), isNull);
    expect(store.hasPage('b3', 0), false);
  });

  test('a book already downloaded is not re-fetched on re-enqueue', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend();

    await manager.enqueueBook(backend,
        bookId: 'b4',
        seriesId: 's1',
        seriesTitle: 'Series One',
        title: 'Book 4',
        totalPages: 2);
    await _waitUntil(
        () => store.getTask('b4')?.state == DownloadState.done);

    await manager.enqueueBook(backend,
        bookId: 'b4',
        seriesId: 's1',
        seriesTitle: 'Series One',
        title: 'Book 4',
        totalPages: 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(backend.fetchCalls['b4_0'], 1);
    expect(backend.fetchCalls['b4_1'], 1);
  });

  test('a chapter queued with 0 pages resolves its length before downloading',
      () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend(bookPages: {'sw1': 3});

    await manager.enqueueBook(backend,
        bookId: 'sw1',
        seriesId: 's',
        seriesTitle: 'Suwayomi series',
        title: 'Ch 1',
        totalPages: 0);
    await _waitUntil(() => store.getTask('sw1')?.state == DownloadState.done);

    expect(store.getTask('sw1')!.totalPages, 3);
    expect(store.hasPage('sw1', 2), true);
  });

  test('each task is fetched from its own server', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final komga = _FakeBackend(id: 'komga');
    final suwayomi = _FakeBackend(id: 'suwayomi');

    await manager.enqueueBook(komga,
        bookId: 'k1', seriesId: 's', seriesTitle: 'K', title: 'K1', totalPages: 2);
    await manager.enqueueBook(suwayomi,
        bookId: 'w1', seriesId: 's', seriesTitle: 'W', title: 'W1', totalPages: 2);
    await _waitUntil(() =>
        store.getTask('k1')?.state == DownloadState.done &&
        store.getTask('w1')?.state == DownloadState.done);

    expect(komga.fetchCalls.keys.every((k) => k.startsWith('k1')), true);
    expect(suwayomi.fetchCalls.keys.every((k) => k.startsWith('w1')), true);
    expect(store.getTask('w1')!.serverId, 'suwayomi');
  });

  test('reorder and moveToTop change the queue order', () async {
    final store = DownloadStore();
    await store.init();
    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend(delay: const Duration(seconds: 5));

    // Three books in the queue; the two slow ones start running, so order
    // is checked on the stored tasks, not on what happens to download first.
    for (final id in ['a', 'b', 'c']) {
      await manager.enqueueBook(backend,
          bookId: id, seriesId: 's', seriesTitle: 'S', title: id, totalPages: 3);
    }
    expect(store.listTasks().map((t) => t.bookId), ['a', 'b', 'c']);

    await manager.reorder(['c', 'a', 'b']);
    expect(store.listTasks().map((t) => t.bookId), ['c', 'a', 'b']);

    await manager.moveToTop('b');
    expect(store.listTasks().first.bookId, 'b');
  });

  test('resumePending restarts queued and interrupted tasks after a restart',
      () async {
    final store = DownloadStore();
    await store.init();
    // What a previous run left behind: one waiting, one cut off mid-download,
    // one for a server this device no longer has.
    for (final (id, state, server) in [
      ('waiting', DownloadState.queued, 'srv'),
      ('cut-off', DownloadState.running, 'srv'),
      ('orphan', DownloadState.queued, 'gone'),
    ]) {
      await store.saveTask(DownloadTask(
        bookId: id,
        seriesId: 's1',
        seriesTitle: 'S',
        title: id,
        totalPages: 2,
        state: state,
        serverId: server,
      ));
    }

    final manager = _track(DownloadManager(store: store));
    final backend = _FakeBackend();
    await manager.resumePending({'srv': backend});
    await _waitUntil(() =>
        store.getTask('waiting')!.state == DownloadState.done &&
        store.getTask('cut-off')!.state == DownloadState.done);

    // Nothing reaches a server it does not know.
    expect(store.getTask('orphan')!.state, DownloadState.queued);
    expect(backend.fetchCalls.keys.any((k) => k.startsWith('orphan')), isFalse);
  });

  test('resumePending retries downloads cut off by a network error only',
      () async {
    final store = DownloadStore();
    await store.init();
    for (final (id, error) in [
      ('cut-off', 'DioException [connection error]: Connection reset'),
      ('empty', 'Bad state: This chapter has no pages'),
    ]) {
      await store.saveTask(DownloadTask(
        bookId: id,
        seriesId: 's1',
        seriesTitle: 'S',
        title: id,
        totalPages: 2,
        state: DownloadState.failed,
        error: error,
        serverId: 'srv',
      ));
    }

    final manager = _track(DownloadManager(store: store));
    await manager.resumePending({'srv': _FakeBackend()});
    await _waitUntil(
        () => store.getTask('cut-off')!.state == DownloadState.done);
    expect(store.getTask('empty')!.state, DownloadState.failed);
  });
}
