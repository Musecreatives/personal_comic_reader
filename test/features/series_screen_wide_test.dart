import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:shaddai_reader/app/providers.dart';
import 'package:shaddai_reader/core/backend/models.dart';
import 'package:shaddai_reader/core/backend/reader_backend.dart';
import 'package:shaddai_reader/core/downloads/download_manager.dart';
import 'package:shaddai_reader/core/downloads/download_models.dart';
import 'package:shaddai_reader/features/series/series_screen.dart';

class _FakeBackend implements ReaderBackend {
  final Series series;
  final List<Book> books;
  _FakeBackend(this.series, this.books);

  @override
  ServerConfig get config => const ServerConfig(
        id: 'fake',
        name: 'Fake',
        type: ServerType.komga,
        baseUrl: 'http://fake.local',
        username: 'u',
      );

  @override
  Future<Series> getSeries(String id) async => series;
  @override
  Future<List<Book>> listBooks(String seriesId) async => books;
  @override
  Map<String, String> get imageHeaders => const {};

  @override
  Future<void> authenticate() => throw UnimplementedError();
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
  Future<List<Library>> listLibraries() => throw UnimplementedError();
  @override
  Future<Book> getBook(String id) => throw UnimplementedError();
  @override
  Future<Uri> pageUri(String bookId, int pageIndex) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> fetchPage(String bookId, int pageIndex) =>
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
  String thumbnailUrlForSeries(String seriesId) => '';
  @override
  String thumbnailUrlForBook(String bookId) => '';
}

class _FakeManager extends Fake implements DownloadManager {
  final enqueued = <String>[];
  @override
  Future<void> enqueueBook(
    ReaderBackend backend, {
    required String bookId,
    required String seriesId,
    required String seriesTitle,
    required String title,
    required int totalPages,
  }) async =>
      enqueued.add(bookId);
}

void main() {
  testWidgets(
      'on a wide (desktop) screen, the chapter list actually renders rows',
      (tester) async {
    final series = const Series(
      id: 's1',
      libraryId: 'lib1',
      title: 'Test Series',
      booksCount: 5,
      booksReadCount: 0,
      booksUnreadCount: 5,
    );
    final books = List.generate(
      5,
      (i) => Book(
        id: 'b$i',
        seriesId: 's1',
        title: 'Chapter $i',
        number: '$i',
        pageCount: 10,
        completed: false,
      ),
    );
    final fakeBackend = _FakeBackend(series, books);

    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chaptersNewestFirstProvider.overrideWith((ref) => true),
          activeBackendProvider.overrideWith((ref) async => fakeBackend),
        ],
        child: const MaterialApp(
          home: SeriesScreen(seriesId: 's1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Chapter 0'), findsOneWidget);
    expect(find.text('Chapter 4'), findsOneWidget);
  });

  // Phone, and the tablet sizes CLAUDE.md asks for.
  for (final size in const [Size(390, 844), Size(1101, 688), Size(688, 1101)]) {
    testWidgets('only a download that is moving shows a spinner at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final books = [
        for (var i = 0; i < 2; i++)
          Book(id: 'b$i', seriesId: 's1', title: 'Chapter $i', number: '$i',
              pageCount: 10, completed: false),
      ];
      DownloadTask task(String id, DownloadState state) => DownloadTask(
          bookId: id, seriesId: 's1', seriesTitle: 'T', title: id,
          totalPages: 10, state: state);
      final manager = _FakeManager();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          chaptersNewestFirstProvider.overrideWith((ref) => false),
          activeBackendProvider.overrideWith((ref) async => _FakeBackend(
              const Series(id: 's1', libraryId: 'l', title: 'Test Series',
                  booksCount: 2, booksReadCount: 0, booksUnreadCount: 2),
              books)),
          downloadManagerProvider.overrideWithValue(manager),
          downloadQueueProvider.overrideWith((ref) => Stream.value([
                task('b0', DownloadState.failed),
                task('b1', DownloadState.paused),
              ])),
        ],
        child: const MaterialApp(home: SeriesScreen(seriesId: 's1')),
      ));
      await tester.pumpAndSettle(); // an endless spinner would time out here
      expect(find.byType(CircularProgressIndicator), findsNothing);

      final retry = find.byTooltip('Download failed. Try again');
      await tester.ensureVisible(retry);
      expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
      await tester.tap(retry);
      expect(manager.enqueued, ['b0']);
    });
  }
}
