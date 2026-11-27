/// Plain data models shared by every [ReaderBackend] implementation.
///
/// These are intentionally server-agnostic: each backend adapter is
/// responsible for mapping its own wire format onto these types.
library;

class PagedResult<T> {
  final List<T> items;
  final int page;
  final int size;
  final int totalPages;
  final int totalElements;

  const PagedResult({
    required this.items,
    required this.page,
    required this.size,
    required this.totalPages,
    required this.totalElements,
  });

  bool get hasNext => page + 1 < totalPages;
}

class Library {
  final String id;
  final String name;

  const Library({required this.id, required this.name});
}

/// Publication status in the shape both Komga and the app understand.
enum SeriesStatus {
  ongoing('Ongoing'),
  ended('Ended'),
  hiatus('On hiatus'),
  abandoned('Cancelled');

  final String label;
  const SeriesStatus(this.label);

  /// Reads Komga's ONGOING/ENDED/HIATUS/ABANDONED and Suwayomi's
  /// ONGOING/COMPLETED/PUBLISHING_FINISHED/ON_HIATUS/CANCELLED. Unknown
  /// and missing values are null: no status shown beats a wrong one.
  static SeriesStatus? parse(Object? raw) => switch ('$raw'.toUpperCase()) {
    'ONGOING' => ongoing,
    'ENDED' || 'COMPLETED' || 'PUBLISHING_FINISHED' => ended,
    'HIATUS' || 'ON_HIATUS' => hiatus,
    'ABANDONED' || 'CANCELLED' => abandoned,
    _ => null,
  };
}

class Series {
  final String id;
  final String libraryId;
  final String title;
  final String? summary;
  final int booksCount;
  final int booksReadCount;
  final int booksUnreadCount;
  final String? thumbnailUrl;

  /// Where the title comes from on servers that aggregate several - the
  /// Suwayomi extension, e.g. "Read Comics Online (EN)". Null elsewhere.
  final String? sourceName;

  /// A wide image for the series page backdrop, picked in "Refresh cover &
  /// details" (Suwayomi only). Null means the cover is used.
  final String? bannerUrl;

  /// "Writer · Artist" - only imported comics with a ComicInfo.xml so far.
  final String? credits;

  /// Short facts shown as pills (year, publisher, genres).
  final List<String> tags;

  /// Whether the series is still coming out. Null when the server doesn't
  /// say.
  final SeriesStatus? status;

  const Series({
    required this.id,
    required this.libraryId,
    required this.title,
    this.summary,
    required this.booksCount,
    required this.booksReadCount,
    required this.booksUnreadCount,
    this.thumbnailUrl,
    this.sourceName,
    this.bannerUrl,
    this.credits,
    this.tags = const [],
    this.status,
  });

  bool get isFullyRead => booksCount > 0 && booksUnreadCount == 0;
}

class Book {
  final String id;
  final String seriesId;
  final String title;
  final String number;
  final int pageCount;
  final int? readProgressPage;
  final bool completed;
  final String? thumbnailUrl;

  /// When the server got this chapter (Komga: added to the library;
  /// Suwayomi: released by the source). Null where unknown. Updates
  /// sorts and groups by it.
  final DateTime? addedAt;

  const Book({
    required this.id,
    required this.seriesId,
    required this.title,
    required this.number,
    required this.pageCount,
    this.readProgressPage,
    required this.completed,
    this.thumbnailUrl,
    this.addedAt,
  });

  double get progressRatio =>
      pageCount == 0 ? 0 : (readProgressPage ?? 0) / pageCount;
}

class Collection {
  final String id;
  final String name;
  final int seriesCount;

  const Collection({
    required this.id,
    required this.name,
    required this.seriesCount,
  });
}

class ReadList {
  final String id;
  final String name;
  final int bookCount;

  const ReadList({
    required this.id,
    required this.name,
    required this.bookCount,
  });
}

enum SeriesSort { title, dateAdded, dateUpdated, releaseDate, lastRead }

enum SortDirection { asc, desc }
