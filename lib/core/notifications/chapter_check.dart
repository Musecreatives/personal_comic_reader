import '../backend/models.dart';
import '../backend/reader_backend.dart';
import '../downloads/download_manager.dart';
import '../sync/sync_client.dart';
import 'chapter_watch_store.dart';

/// One series that gained chapters since the last check.
class NewChapters {
  final String key;
  final String seriesTitle;
  final int count;

  /// How many of them are new.
  final int added;
  const NewChapters(this.key, this.seriesTitle, this.count, this.added);
}

/// Compares each server's "continue reading" series with [counts] (updated
/// in place) and returns those whose chapter count went up. A series seen
/// for the first time is only recorded. A server that can't be reached is
/// skipped and keeps its old counts.
Future<List<NewChapters>> findNewChapters(
  Iterable<ReaderBackend> backends,
  Map<String, int> counts,
) async {
  final found = <NewChapters>[];
  for (final backend in backends) {
    List<Series> series;
    try {
      series = await backend.continueReading();
    } catch (_) {
      continue;
    }
    for (final s in series) {
      final key = '${backend.config.id}|${s.id}';
      final last = counts[key];
      if (last != null && s.booksCount > last) {
        found.add(NewChapters(key, s.title, s.booksCount, s.booksCount - last));
      }
      counts[key] = s.booksCount;
    }
  }
  return found;
}

/// Whether ntfy tells this reader instead of the app. Checked with the
/// server each time, so alerts turned off on another device, or a signed-out
/// app ([client] null), never leave this one silent.
Future<bool> leftToNtfy(SyncClient? client, ChapterWatchStore store) async {
  if (client == null || !await store.loadQuiet()) return false;
  try {
    final on = (await client.alerts()).enabled;
    if (!on) await store.saveQuiet(false);
    return on;
  } catch (_) {
    return false; // Twice is better than not at all.
  }
}

/// Queues the unread ones among each series' newest chapters. [pending] is
/// how many are new per `<serverId>|<seriesId>`; a series leaves it once
/// queued, and stays for next time when its server can't be reached.
Future<void> downloadNewChapters(
  Iterable<ReaderBackend> backends,
  Map<String, int> pending,
  DownloadManager manager,
) async {
  final byId = {for (final b in backends) b.config.id: b};
  for (final MapEntry(:key, value: added) in pending.entries.toList()) {
    final cut = key.indexOf('|');
    final backend = byId[key.substring(0, cut)];
    final seriesId = key.substring(cut + 1);
    if (backend == null) {
      pending.remove(key); // The server was removed.
      continue;
    }
    try {
      final books = await backend.listBooks(seriesId);
      final fresh = books.skip(books.length > added ? books.length - added : 0);
      await manager.enqueueBooks(backend, [...fresh.where((b) => !b.completed)],
          seriesId, (await backend.getSeries(seriesId)).title);
      pending.remove(key);
    } catch (_) {}
  }
}
