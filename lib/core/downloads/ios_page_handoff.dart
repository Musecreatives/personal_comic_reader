import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:path_provider/path_provider.dart';

import '../network/image_origins.dart';
import 'download_manager.dart';
import 'download_models.dart' show DownloadState;
import 'download_store.dart' show notAnImage;

/// iOS freezes the app a few seconds after it leaves the screen, and the
/// download loop with it. So when it leaves, the pages still to fetch go to
/// iOS's own background downloader (URLSession), which keeps going while
/// the app is suspended or the screen is off. When the app is back,
/// [collectHandedOffPages] moves the finished files into the download store
/// and the loop carries on with whatever is left. (Swiping the app away
/// cancels them: iOS's rule, not ours.)
const _group = 'chapterPages';
const _dir = 'page_handoff';

/// ponytail: one cap for the whole queue; iOS copes with more, but a
/// thousand pages is already a long night.
const _maxPages = 1000;

Future<void> handOffPages(DownloadManager manager) async {
  final store = manager.store;
  final tasks = <DownloadTask>[];
  for (final t in store.listTasks()) {
    if (t.state != DownloadState.queued && t.state != DownloadState.running) continue;
    final backend = manager.backendFor(t.bookId);
    if (backend == null) continue;
    final fetchId = t.sourceBookId ?? t.bookId;
    try {
      var total = t.totalPages;
      if (total == 0) {
        total = (await backend.getBook(fetchId)).pageCount;
        // Remembered, so the chapter can be finished with no server later.
        final now = store.getTask(t.bookId);
        if (now != null) await store.saveTask(now.copyWith(totalPages: total));
      }
      for (var p = t.downloadedPages; p < total && tasks.length < _maxPages; p++) {
        if (store.hasPage(fetchId, p)) continue;
        final uri = await backend.pageUri(fetchId, p);
        if (!uri.scheme.startsWith('http')) break; // local files need no help
        tasks.add(DownloadTask(
          url: '$uri',
          headers: imageHeadersFor('$uri', backend.imageHeaders),
          filename: '${Uri.encodeComponent(fetchId)}__$p',
          directory: _dir,
          baseDirectory: BaseDirectory.applicationSupport,
          group: _group,
          updates: Updates.none,
          requiresWiFi: store.wifiOnly,
          retries: 3,
        ));
      }
    } catch (_) {
      // That chapter waits for the app to come back, as before.
    }
    if (tasks.length >= _maxPages) break;
  }
  if (tasks.isNotEmpty) await FileDownloader().enqueueAll(tasks);
}

/// Stops what iOS is still fetching (the loop takes over again) and stores
/// every page it finished. Run before the queue resumes.
Future<void> collectHandedOffPages(DownloadManager manager) async {
  await FileDownloader().reset(group: _group);
  final dir = Directory('${(await getApplicationSupportDirectory()).path}/$_dir');
  if (!await dir.exists()) return;
  await for (final f in dir.list()) {
    if (f is! File) continue;
    final name = f.uri.pathSegments.last;
    final cut = name.lastIndexOf('__');
    final page = cut < 0 ? null : int.tryParse(name.substring(cut + 2));
    if (page != null) {
      final fetchId = Uri.decodeComponent(name.substring(0, cut));
      final bytes = await f.readAsBytes();
      if (!notAnImage(bytes) && !manager.store.hasPage(fetchId, page)) {
        await manager.store.putPage(fetchId, page, bytes);
      }
    }
    await f.delete();
  }
}
