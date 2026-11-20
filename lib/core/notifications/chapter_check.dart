import '../backend/models.dart';
import '../backend/reader_backend.dart';

/// One series that gained chapters since the last check.
class NewChapters {
  final String key;
  final String seriesTitle;
  final int count;
  const NewChapters(this.key, this.seriesTitle, this.count);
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
        found.add(NewChapters(key, s.title, s.booksCount));
      }
      counts[key] = s.booksCount;
    }
  }
  return found;
}
