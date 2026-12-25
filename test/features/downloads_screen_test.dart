import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shaddai_reader/app/providers.dart';
import 'package:shaddai_reader/core/backend/reader_backend.dart';
import 'package:shaddai_reader/core/downloads/download_manager.dart';
import 'package:shaddai_reader/core/downloads/download_models.dart';
import 'package:shaddai_reader/core/downloads/download_store.dart';
import 'package:shaddai_reader/core/storage/server_store.dart';
import 'package:shaddai_reader/features/downloads/downloads_screen.dart';

const _komga = ServerConfig(
    id: 'komga', name: 'K', type: ServerType.komga, baseUrl: 'http://k', username: 'u');
const _suwayomi = ServerConfig(
    id: 'suwa', name: 'S', type: ServerType.suwayomi, baseUrl: 'http://s', username: 'u');

DownloadTask _task(String id, DownloadState state, {String? error}) => DownloadTask(
    bookId: id, seriesId: '7', seriesTitle: 'Lookism', title: 'Chapter $id',
    totalPages: 30, downloadedPages: 30, state: state, serverId: 'suwa', error: error);

class _Downloads extends Fake implements DownloadStore {
  final List<DownloadTask> tasks;
  _Downloads(this.tasks);
  @override
  List<DownloadTask> listTasks() => tasks;
  @override
  bool get wifiOnly => false;
  @override
  bool get autoDownload => false;
  @override
  bool deleteAfterReading = false;
  @override
  Future<void> setDeleteAfterReading(bool value) async => deleteAfterReading = value;
  @override
  int get totalSize => 1 << 20;
  @override
  int sizeForSeries(String seriesId) => 1 << 20;
}

class _Servers extends Fake implements ServerStore {
  String? active = 'komga';
  @override
  String? getActiveServerId() => active;
  @override
  Future<void> setActiveServerId(String? id) async => active = id;
}

void main() {
  // Phone, and the tablet sizes CLAUDE.md asks for: overflow fails the test.
  for (final size in const [Size(375, 667), Size(1101, 688), Size(688, 1101)]) {
    Future<_Servers> open(WidgetTester tester, List<DownloadTask> tasks) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final servers = _Servers();
      final store = _Downloads(tasks);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          downloadStoreProvider.overrideWithValue(store),
          downloadManagerProvider.overrideWithValue(DownloadManager(store: store)),
          serverStoreProvider.overrideWithValue(servers),
          serverListProvider.overrideWithValue(const [_komga, _suwayomi]),
          allBackendsProvider.overrideWith((ref) async => const []),
          activeBackendProvider.overrideWith((ref) async => null),
        ],
        child: MaterialApp.router(
          routerConfig: GoRouter(routes: [
            GoRoute(path: '/', builder: (_, _) => const DownloadsScreen()),
            GoRoute(path: '/series/:id', builder: (_, s) => Text('series ${s.pathParameters['id']}')),
            GoRoute(path: '/read/:id', builder: (_, s) => Text('read ${s.pathParameters['id']}')),
          ]),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      return servers;
    }

    testWidgets('a downloaded title opens on the server it came from at $size', (tester) async {
      final servers = await open(tester, [_task('1', DownloadState.done)]);
      // Nothing left to fetch: straight to what's on the device.
      await tester.tap(find.text('Lookism'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('series 7'), findsOneWidget);
      expect(servers.active, 'suwa');
    });

    testWidgets('a finished chapter in the queue opens to read at $size', (tester) async {
      final servers = await open(
          tester, [_task('1', DownloadState.done), _task('2', DownloadState.paused)]);
      // Below the settings on a small phone.
      await tester.scrollUntilVisible(find.textContaining('TAP TO READ'), 100,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.textContaining('TAP TO READ'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('read 1'), findsOneWidget);
      expect(servers.active, 'suwa');
    });

    testWidgets('a download setting flips where you tap it at $size', (tester) async {
      await open(tester, [_task('2', DownloadState.paused)]);
      final row = find.ancestor(
          of: find.text('Delete after reading'), matching: find.byType(Row)).first;
      final toggle = find.descendant(of: row, matching: find.byType(Switch));
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.widget<Switch>(toggle).value, isTrue);
    });

    testWidgets('failed chapters say why in plain words at $size', (tester) async {
      await open(tester, [
        _task('1', DownloadState.failed,
            error: 'FormatException: The server sent something that is not a page'),
        _task('2', DownloadState.failed,
            error: 'DioException [connection error]: The connection errored'),
        _task('3', DownloadState.failed,
            error: 'DioException [bad response]: This exception was thrown because '
                'the response has a status code of 404 and RequestOptions'),
      ]);
      expect(find.textContaining('Exception'), findsNothing);
      for (final reason in [
        "The server sent something that isn't a page",
        "Can't reach the server",
        'No longer on the server',
      ]) {
        await tester.scrollUntilVisible(find.text(reason), 100,
            scrollable: find.byType(Scrollable).first);
        expect(find.textContaining('Exception'), findsNothing);
      }
    });
  }
}
