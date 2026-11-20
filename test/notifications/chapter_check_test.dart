import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/backend/models.dart';
import 'package:shaddai_reader/core/backend/reader_backend.dart';
import 'package:shaddai_reader/core/notifications/chapter_check.dart';
import 'package:shaddai_reader/core/notifications/chapter_watch_store.dart';

class _Backend extends Fake implements ReaderBackend {
  int chapters = 10;
  bool down = false;

  @override
  ServerConfig get config => const ServerConfig(
      id: 's1', name: 'S', type: ServerType.suwayomi, baseUrl: 'x', username: 'u');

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
