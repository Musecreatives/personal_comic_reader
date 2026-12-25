import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/backend/models.dart';
import 'package:shaddai_reader/core/backend/reader_backend.dart';
import 'package:shaddai_reader/core/downloads/download_manager.dart';
import 'package:shaddai_reader/core/notifications/chapter_check.dart';
import 'package:shaddai_reader/core/notifications/chapter_watch_store.dart';

class _Manager extends Fake implements DownloadManager {
  final queued = <String>[];
  @override
  Future<void> enqueueBooks(ReaderBackend backend, List<Book> books,
          String seriesId, String seriesTitle) async =>
      queued.addAll(books.map((b) => b.id));
}

class _Backend extends Fake implements ReaderBackend {
  int chapters = 10;
  bool down = false;

  @override
  ServerConfig get config => const ServerConfig(
      id: 's1', name: 'S', type: ServerType.suwayomi, baseUrl: 'x', username: 'u');

  @override
  Future<Series> getSeries(String id) async => (await continueReading()).single;

  @override
  Future<List<Book>> listBooks(String seriesId) async {
    if (down) throw Exception('no network');
    return [
      for (var i = 1; i <= chapters; i++)
        Book(id: 'c$i', seriesId: seriesId, title: 'Chapter $i', number: '$i',
            pageCount: 10, completed: i == 11),
    ];
  }

  @override
  Future<List<Series>> continueReading() async {
    if (down) throw Exception('no network');
    return [
      Series(
          id: '7',
          libraryId: 'l',
          title: 'Absolute Regression',
          booksCount: chapters,
          booksReadCount: 1,
          booksUnreadCount: chapters - 1),
    ];
  }
}

void main() {
  test('queues only the new unread chapters, and keeps trying a server that is down',
      () async {
    final b = _Backend()..chapters = 13;
    final manager = _Manager();
    final pending = {'s1|7': 3, 'gone|1': 2};

    b.down = true;
    await downloadNewChapters([b], pending, manager);
    expect(pending, {'s1|7': 3}, reason: 'the removed server is dropped');

    b.down = false;
    await downloadNewChapters([b], pending, manager);
    expect(manager.queued, ['c12', 'c13'], reason: '11 is already read');
    expect(pending, isEmpty);
  });

  test('notifies only when a known series gains chapters', () async {
    final b = _Backend();
    final counts = <String, int>{};

    expect(await findNewChapters([b], counts), isEmpty, reason: 'first sighting');
    expect(counts, {'s1|7': 10});

    expect(await findNewChapters([b], counts), isEmpty, reason: 'unchanged');

    b.chapters = 12;
    final found = await findNewChapters([b], counts);
    expect(found.single.seriesTitle, 'Absolute Regression');
    expect(found.single.count, 12);
    expect(found.single.added, 2);

    b.down = true;
    expect(await findNewChapters([b], counts), isEmpty);
    expect(counts, {'s1|7': 12}, reason: 'an unreachable server keeps its counts');
  });

  test('store round-trips counts and servers, and survives a bad file', () async {
    final dir = await Directory.systemTemp.createTemp('chapter_watch');
    addTearDown(() => dir.delete(recursive: true));
    final store = ChapterWatchStore(dir.path);

    expect(await store.loadCounts(), isEmpty);
    await store.saveCounts({'s1|7': 3});
    expect(await store.loadCounts(), {'s1|7': 3});

    await store.saveServers([_Backend().config]);
    expect((await store.loadServers()).single.id, 's1');

    await File('${dir.path}${Platform.pathSeparator}chapter_watch.json').writeAsString('{bro');
    expect(await store.loadCounts(), isEmpty);
  });
}
