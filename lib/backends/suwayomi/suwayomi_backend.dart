import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/debug/debug_log.dart';

import '../../core/backend/models.dart';
import '../../core/share/page_share.dart' show sourceUrl;
import '../../core/discovery/recommender.dart';
import '../../core/backend/reader_backend.dart';
import '../../core/network/retry_interceptor.dart';
import '../../core/metadata/cover_candidates.dart';
import '../../core/sources/linked_sources.dart';
import 'member_library.dart';

/// Manga meta keys for a cover and details picked in "Refresh cover &
/// details". Suwayomi can't take an uploaded cover, so the picked image's
/// address is kept here and read back by this app (other Suwayomi clients
/// keep showing the source's cover).
const coverMetaKey = 'shaddai.cover';
const bannerMetaKey = 'shaddai.banner';
const detailsMetaKey = 'shaddai.details';

/// The `meta { key value }` nodes of a manga as a map.
Map<String, String> metaMap(Object? nodes) => {
      for (final n in (nodes as List?) ?? const [])
        if (n is Map && n['key'] is String && n['value'] is String)
          n['key'] as String: n['value'] as String,
    };

/// Two sources' names for one title compare equal under this: case,
/// punctuation and spacing differ between extensions ("Chronicles Of The
/// Demon Faction" vs "Chronicles of the Demon Faction!").
String sameTitleKey(String title) =>
    title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9À-￿]+'), '');

/// Where you stand, moved from one source's chapter list onto another's
/// when a title migrates. Sources disagree on which chapters exist (one
/// has 12.5, another skips an extra), so it isn't a one-to-one copy:
/// every chapter up to the furthest one you finished becomes read, and a
/// chapter you were partway through (past that) keeps its page. Numbers
/// match to one decimal place.
({List<int> read, Map<int, int> pages}) carryProgress(
  List<({double number, bool read, int page})> from,
  List<({int id, double number})> to,
) {
  double key(double n) => (n * 10).roundToDouble() / 10;
  final finished = from.where((c) => c.read).map((c) => key(c.number));
  final furthest = finished.isEmpty
      ? double.negativeInfinity
      : finished.reduce((a, b) => a > b ? a : b);
  final partial = {
    for (final c in from)
      if (!c.read && c.page > 0 && key(c.number) > furthest)
        key(c.number): c.page,
  };
  return (
    read: [
      for (final c in to)
        if (key(c.number) <= furthest) c.id,
    ],
    pages: {for (final c in to) c.id: ?partial[key(c.number)]},
  );
}

/// The summary, genres and status saved over the source's own, from the
/// details meta value. Missing or unreadable means none.
({String? summary, List<String>? genres, String? status}) parseDetailsOverride(String? raw) {
  if (raw == null) return (summary: null, genres: null, status: null);
  try {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return (
      summary: j['summary'] as String?,
      genres: (j['genres'] as List?)?.whereType<String>().toList(),
      status: j['status'] as String?,
    );
  } catch (_) {
    return (summary: null, genres: null, status: null);
  }
}

/// One copy of a title in the Sources sheet: the main series or a backup.
typedef SourceCopy = ({
  int id,
  String title,
  String source,
  int chapters,
  String? newest,
  CopyStats stats,
});

/// Suwayomi's optional basic-auth login as request headers; empty when no
/// username is set, so an open server keeps working unchanged.
Map<String, String> suwayomiAuthHeaders(String username, String password) =>
    username.isEmpty
        ? const {}
        : {
            'Authorization':
                'Basic ${base64Encode(utf8.encode('$username:$password'))}',
          };

/// Suwayomi (Tachidesk) GraphQL implementation of [ReaderBackend].
///
/// Verified against a live instance with real content. Suwayomi's login
/// is optional basic auth: with a username set, every request and image
/// load sends it; without one, nothing is sent (an open, Tailscale-only
/// server).
///
/// Maps our model onto Suwayomi's: a [Library] is a Category, a [Series]
/// is a Manga, and a [Book] is a Chapter. Collections and reading lists
/// have no Suwayomi equivalent distinct from categories (already used as
/// libraries), so both return empty lists.
class SuwayomiBackend implements ReaderBackend, SeriesMetadataEditor {
  @override
  final ServerConfig config;
  final Dio _dio;

  /// One fetchChapterPages per chapter, shared by pages requested together.
  final Map<String, Future<void>> _fetchedChapters = {};
  final Map<String, String> _chapterMangaId = {};
  // Suwayomi's REST page-serving route (/api/v1/manga/{id}/chapter/{N}/page/{i})
  // takes each chapter's *sourceOrder* - its 1-based position within the
  // manga's chapter list - not its GraphQL database id. The two only
  // coincide by chance for a manga's very first chapter; anything with
  // split/special chapters (22.1, 22.2, ...) diverges immediately.
  // Verified live: chapter id 326 (chapterNumber 22.1) serves at
  // .../chapter/23/... where 23 is its sourceOrder, and 404s at any other
  // path segment.
  final Map<String, int> _chapterSourceOrder = {};
  final Map<String, double> _chapterNumber = {};

  // A friend on the shared server keeps their own library and progress in
  // the sync service (member_library.dart); everything else - sources,
  // chapters, pages - is Suwayomi's, through the gateway.
  late final MemberLibraryApi _members = MemberLibraryApi(_dio);
  bool? _member;
  Map<int, MemberTitle>? _memberLib;

  /// Whether this is a friend's connection through the gateway. Asked once
  /// the server answers; while offline it counts as the owner's.
  Future<bool> get isMember async {
    final known = _member;
    if (known != null) return known;
    final answer = await _members.isMember();
    if (answer != null) _member = answer;
    return answer ?? false;
  }

  Future<Map<int, MemberTitle>> _memberLibrary({bool fresh = false}) async {
    if (fresh || _memberLib == null) {
      _memberLib = {for (final t in await _members.library()) t.mangaId: t};
    }
    return _memberLib!;
  }

  /// A Suwayomi manga node with the friend's own read count in place of
  /// the owner's.
  Map<String, dynamic> _asMember(Map<String, dynamic> e, MemberTitle? t) {
    final total = e['chapters']?['totalCount'] as int? ?? 0;
    final read = (t?.readCount ?? 0).clamp(0, total);
    return {...e, 'unreadCount': total - read, 'inLibrary': t != null};
  }

  /// A Suwayomi chapter node with the friend's own read state and page.
  Map<String, dynamic> _memberChapter(
      Map<String, dynamic> n, MemberTitle? t, Map<int, Map<String, dynamic>> progress) {
    final s = memberChapterState(
      number: (n['chapterNumber'] as num?)?.toDouble(),
      readThrough: t?.readThrough,
      record: progress[n['id']],
    );
    return {...n, 'isRead': s.read, 'lastPageRead': s.page};
  }

  Future<List<Series>> _memberSeries({String? category, SeriesSort sort = SeriesSort.title}) async {
    final lib = await _memberLibrary(fresh: true);
    final ids = [
      for (final t in lib.values)
        if (category == null ||
            (category.isEmpty
                ? t.categories.isEmpty
                : t.categories.contains(category)))
          t.mangaId,
    ];
    if (ids.isEmpty) return const [];
    final data = await _gql(
      'query(\$ids: [Int!]) { mangas(filter: {id: {in: \$ids}}) { nodes { $_libraryFields } } }',
      {'ids': ids},
    );
    // ponytail: "Last read" here is the owner's read dates; the friend's
    // progress records carry no time yet.
    return [
      for (final e in sortLibraryNodes(data['mangas']['nodes'] as List, sort))
        _seriesFromJson(_asMember(e, lib[e['id']])),
    ];
  }

  /// The friend's library chapters, newest released first, with their state.
  Future<List<Map<String, dynamic>>> _memberChapters({bool startedOnly = false, int first = 200}) async {
    final lib = await _memberLibrary(fresh: true);
    final ids = [
      for (final t in lib.values)
        if (!startedOnly || t.readCount > 0) t.mangaId,
    ];
    if (ids.isEmpty) return const [];
    final data = await _gql(
      'query(\$ids: [Int!]) { chapters(filter: {mangaId: {in: \$ids}}, '
      'order: [{by: UPLOAD_DATE, byType: DESC}], first: $first) { nodes { '
      'id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder uploadDate } } }',
      {'ids': ids},
    );
    final progress = await _members.progress(ids);
    return [
      for (final n in (data['chapters']['nodes'] as List).cast<Map<String, dynamic>>())
        _memberChapter(n, lib[n['mangaId']], progress),
    ];
  }

  /// Adds [mangaId] to a friend's library, as an import or "Add" does.
  Future<void> addToMemberLibrary(int mangaId,
      {List<String> categories = const [], double? readThrough, int readCount = 0}) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { title sourceId } }',
      {'id': mangaId},
    );
    final t = MemberTitle(
      mangaId: mangaId,
      title: data['manga']['title'] as String? ?? 'Untitled',
      sourceId: '${data['manga']['sourceId']}',
      categories: categories,
      readThrough: readThrough,
      readCount: readCount,
    );
    await _members.put(t);
    _memberLib?[mangaId] = t;
    try {
      await _fetchChaptersFromSource(mangaId);
    } catch (_) {}
  }

  /// Picked covers by series id, learned whenever a series is read with its
  /// meta, so [thumbnailUrlForSeries] (which can't wait on the server)
  /// shows them.
  final Map<String, String> _coverOverrides = {};

  SuwayomiBackend({required this.config, required String password, Dio? dio})
      : imageHeaders = suwayomiAuthHeaders(config.username, password),
        _dio = dio ??
            trackedDio(BaseOptions(
              baseUrl: config.baseUrl,
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
            )) {
    _dio.options.headers.addAll(imageHeaders);
    _dio.interceptors.add(RetryInterceptor(dio: _dio));
  }

  /// Basic auth for API calls and image loads alike; empty when the
  /// server has no login.
  @override
  final Map<String, String> imageHeaders;

  Future<Map<String, dynamic>> _gql(
    String query, [
    Map<String, dynamic>? variables,
  ]) async {
    final res = await _dio.post('/api/graphql', data: {
      'query': query,
      'variables': ?variables,
    });
    final data = res.data as Map<String, dynamic>;
    if (data['errors'] != null) {
      throw Exception('Suwayomi GraphQL error: ${data['errors']}');
    }
    return data['data'] as Map<String, dynamic>;
  }

  @override
  Future<void> authenticate() async {
    await _gql('{ categories { nodes { id } } }');
  }

  @override
  Future<List<Library>> listLibraries() async {
    if (await isMember) {
      // A friend's categories are names on their titles, not Suwayomi's.
      final lib = (await _memberLibrary(fresh: true)).values;
      final names = {for (final t in lib) ...t.categories}.toList()..sort();
      return [
        // Titles with no category, as Suwayomi's own Default holds the
        // owner's. Without it they're in no library at all.
        if (lib.any((t) => t.categories.isEmpty))
          const Library(id: 'member:', name: 'Default'),
        for (final n in names) Library(id: 'member:$n', name: n),
      ];
    }
    final data = await _gql('{ categories { nodes { id name } } }');
    final nodes = data['categories']['nodes'] as List;
    return nodes
        .map((e) => Library(id: '${e['id']}', name: e['name'] as String))
        .toList();
  }

  static const _mangaFields =
      'id title thumbnailUrl inLibrary unreadCount chapters { totalCount } meta { key value }';

  /// [_mangaFields] plus what the library sorts by.
  static const _libraryFields = '$_mangaFields inLibraryAt '
      'latestReadChapter { lastReadAt } latestUploadedChapter { uploadDate }';

  @override
  Future<PagedResult<Series>> listSeries({
    String? libraryId,
    int page = 0,
    int size = 20,
    SeriesSort sort = SeriesSort.title,
    SortDirection direction = SortDirection.asc,
    bool unreadOnly = false,
    String? search,
  }) async {
    List<dynamic> nodes;
    List<Series>? memberItems;
    if (await isMember) {
      memberItems = await _memberSeries(
          category: libraryId?.replaceFirst('member:', ''), sort: sort);
      nodes = const [];
    } else if (libraryId != null) {
      final data = await _gql(
        'query(\$id: Int!) { category(id: \$id) { mangas { nodes { $_libraryFields } } } }',
        {'id': int.parse(libraryId)},
      );
      // A title taken out of the library can keep its category link.
      nodes = (data['category']['mangas']['nodes'] as List)
          .where((e) => e['inLibrary'] != false)
          .toList();
    } else {
      final data = await _gql(
        '{ mangas(condition: {inLibrary: true}) { nodes { $_libraryFields } } }',
      );
      nodes = data['mangas']['nodes'] as List;
    }

    var items =
        memberItems ?? sortLibraryNodes(nodes, sort).map(_seriesFromJson).toList();
    if (unreadOnly) {
      items = items.where((s) => !s.isFullyRead).toList();
    }
    if (search != null && search.isNotEmpty) {
      final q = search.toLowerCase();
      items = items.where((s) => s.title.toLowerCase().contains(q)).toList();
    }

    final start = (page * size).clamp(0, items.length);
    final end = (start + size).clamp(0, items.length);
    return PagedResult(
      items: items.sublist(start, end),
      page: page,
      size: size,
      totalPages: (items.length / size).ceil().clamp(1, 1 << 30),
      totalElements: items.length,
    );
  }

  Series _seriesFromJson(Map<String, dynamic> e) {
    final total = e['chapters']?['totalCount'] as int? ?? 0;
    final unread = e['unreadCount'] as int? ?? 0;
    final id = '${e['id']}';
    final meta = metaMap(e['meta']);
    // Only a read that asked for meta can say an override is gone.
    if (e.containsKey('meta')) {
      final cover = meta[coverMetaKey];
      if (cover == null) {
        _coverOverrides.remove(id);
      } else {
        _coverOverrides[id] = cover;
      }
    }
    final details = parseDetailsOverride(meta[detailsMetaKey]);
    return Series(
      id: id,
      libraryId: '',
      title: e['title'] as String? ?? 'Untitled',
      summary: details.summary ?? e['description'] as String?,
      booksCount: total,
      booksReadCount: total - unread,
      booksUnreadCount: unread,
      thumbnailUrl: thumbnailUrlForSeries(id),
      bannerUrl: meta[bannerMetaKey],
      sourceName: e['source']?['displayName'] as String?,
      tags: details.genres ?? const [],
      // A status picked in "Refresh cover & details" wins over the source's.
      status: SeriesStatus.parse(details.status ?? e['status']),
    );
  }

  @override
  Future<Series> getSeries(String id) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { id title description status thumbnailUrl unreadCount chapters { totalCount } source { displayName } meta { key value } } }',
      {'id': int.parse(id)},
    );
    final manga = data['manga'] as Map<String, dynamic>;
    if (await isMember) {
      return _seriesFromJson(_asMember(manga, (await _memberLibrary())[int.parse(id)]));
    }
    return _seriesFromJson(manga);
  }

  @override
  Future<List<Book>> listBooks(String seriesId) async {
    const query =
        'query(\$id: Int!) { manga(id: \$id) { chapters { nodes { id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder } } } }';
    final id = int.parse(seriesId);
    var nodes =
        (await _gql(query, {'id': id}))['manga']['chapters']['nodes'] as List;
    if (nodes.isEmpty) {
      // Adding a title to the library doesn't make Suwayomi fetch its
      // chapter list - it only stores what a library update or the web UI
      // fetched. A title with nothing stored would show no chapters at all,
      // so ask its source now (this also saves them in Suwayomi).
      try {
        await _fetchChaptersFromSource(id);
      } catch (_) {
        // The source has none (removed/licensed) or is unreachable - an
        // empty list, not an error screen.
        return const [];
      }
      nodes = (await _gql(query, {'id': id}))['manga']['chapters']['nodes'] as List;
    }
    if (await isMember) {
      final t = (await _memberLibrary())[id];
      final progress = await _members.progress([id]);
      nodes = [for (final n in nodes.cast<Map<String, dynamic>>()) _memberChapter(n, t, progress)];
    }
    final books = nodes.map((e) => _bookFromJson(e)).toList();
    books.sort((a, b) =>
        (double.tryParse(a.number) ?? 0).compareTo(double.tryParse(b.number) ?? 0));
    return books;
  }

  Book _bookFromJson(Map<String, dynamic> e) {
    final id = '${e['id']}';
    final mangaId = '${e['mangaId']}';
    _chapterMangaId[id] = mangaId;
    final sourceOrder = e['sourceOrder'] as int?;
    if (sourceOrder != null) _chapterSourceOrder[id] = sourceOrder;
    final number = (e['chapterNumber'] as num?)?.toDouble();
    if (number != null) _chapterNumber[id] = number;
    final pages = e['pageCount'] as int? ?? -1;
    final lastPageRead = e['lastPageRead'] as int? ?? 0;
    final uploaded = int.tryParse('${e['uploadDate'] ?? ''}');
    return Book(
      id: id,
      seriesId: mangaId,
      title: e['name'] as String? ?? 'Chapter ${e['chapterNumber'] ?? ''}',
      number: '${e['chapterNumber'] ?? ''}',
      pageCount: pages < 0 ? 0 : pages,
      readProgressPage: lastPageRead == 0 ? null : lastPageRead,
      completed: e['isRead'] as bool? ?? false,
      thumbnailUrl: thumbnailUrlForSeries(mangaId),
      // The source's release date, in milliseconds. (fetchedAt is no use:
      // on a real library it mostly records when a whole series was added.)
      addedAt: uploaded == null || uploaded == 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(uploaded),
    );
  }

  @override
  Future<Book> getBook(String id) async {
    final book = await _ownerBook(id);
    if (!await isMember) return book;
    final mangaId = int.parse(book.seriesId);
    final progress = await _members.progress([mangaId]);
    final s = memberChapterState(
      number: _chapterNumber[id],
      readThrough: (await _memberLibrary())[mangaId]?.readThrough,
      record: progress[int.parse(id)],
    );
    return Book(
      id: book.id,
      seriesId: book.seriesId,
      title: book.title,
      number: book.number,
      pageCount: book.pageCount,
      readProgressPage: s.page == 0 ? null : s.page,
      completed: s.read,
      thumbnailUrl: book.thumbnailUrl,
      addedAt: book.addedAt,
    );
  }

  Future<Book> _ownerBook(String id) async {
    final data = await _gql(
      'query(\$id: Int!) { chapter(id: \$id) { id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder } }',
      {'id': int.parse(id)},
    );
    final chapter = data['chapter'] as Map<String, dynamic>;
    // Suwayomi reports pageCount -1 until it has actually fetched this
    // chapter's page list from the source (a separate step from fetching
    // the chapter *list* itself, which is all a library-add/sync does).
    // Without this, the reader would build a 0-page view and show nothing.
    if ((chapter['pageCount'] as int? ?? -1) < 0) {
      await _ensureFetched(id);
      final refreshed = await _gql(
        'query(\$id: Int!) { chapter(id: \$id) { id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder } }',
        {'id': int.parse(id)},
      );
      return _bookFromJson(refreshed['chapter'] as Map<String, dynamic>);
    }
    return _bookFromJson(chapter);
  }

  Future<String> _mangaIdFor(String bookId) async {
    final cached = _chapterMangaId[bookId];
    if (cached != null) return cached;
    final book = await getBook(bookId);
    return book.seriesId;
  }

  Future<int> _sourceOrderFor(String bookId) async {
    final cached = _chapterSourceOrder[bookId];
    if (cached != null) return cached;
    await getBook(bookId); // populates _chapterSourceOrder as a side effect
    final refreshed = _chapterSourceOrder[bookId];
    if (refreshed != null) return refreshed;
    throw StateError('Suwayomi chapter $bookId has no sourceOrder');
  }

  Future<void> _ensureFetched(String bookId) {
    return _fetchedChapters.putIfAbsent(
      bookId,
      () => _gql(
        'mutation(\$id: Int!) { fetchChapterPages(input: {chapterId: \$id}) { chapter { id } } }',
        {'id': int.parse(bookId)},
      ).then<void>((_) {}).catchError((Object e) {
        _fetchedChapters.remove(bookId); // let a later page try again
        throw e;
      }),
    );
  }

  @override
  Future<Uri> pageUri(String bookId, int pageIndex) async {
    final mangaId = await _mangaIdFor(bookId);
    final sourceOrder = await _sourceOrderFor(bookId);
    await _ensureFetched(bookId);
    return Uri.parse(
        '${config.baseUrl}/api/v1/manga/$mangaId/chapter/$sourceOrder/page/$pageIndex');
  }

  @override
  Future<Uint8List> fetchPage(String bookId, int pageIndex) async {
    final mangaId = await _mangaIdFor(bookId);
    final sourceOrder = await _sourceOrderFor(bookId);
    await _ensureFetched(bookId);
    final res = await _dio.get<List<int>>(
      '/api/v1/manga/$mangaId/chapter/$sourceOrder/page/$pageIndex',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data!);
  }

  @override
  Future<void> updateProgress(
    String bookId, {
    required int page,
    bool completed = false,
  }) async {
    if (await isMember) {
      final mangaId = int.parse(await _mangaIdFor(bookId));
      await _members.saveProgress(
          [(chapterId: int.parse(bookId), mangaId: mangaId, page: page, read: completed)]);
      final number = _chapterNumber[bookId];
      final t = (await _memberLibrary())[mangaId];
      if (completed && t != null && number != null && number >= 0 &&
          (t.readThrough == null || number > t.readThrough!)) {
        final updated = t.finished(number);
        _memberLib?[mangaId] = updated;
        await _members.put(updated);
      }
      return;
    }
    await _gql(
      'mutation(\$id: Int!, \$page: Int!, \$read: Boolean!) { '
      'updateChapter(input: {id: \$id, patch: {lastPageRead: \$page, isRead: \$read}}) { chapter { id } } }',
      {'id': int.parse(bookId), 'page': page, 'read': completed},
    );
  }

  @override
  Future<List<Series>> continueReading() async {
    if (await isMember) {
      return (await _memberSeries())
          .where((s) => s.booksReadCount > 0 && !s.isFullyRead)
          .take(20)
          .toList();
    }
    final data = await _gql(
      '{ mangas(condition: {inLibrary: true}) { nodes { $_mangaFields } } }',
    );
    final nodes = data['mangas']['nodes'] as List;
    return nodes
        .map((e) => _seriesFromJson(e))
        .where((s) => s.booksReadCount > 0 && !s.isFullyRead)
        .take(20)
        .toList();
  }

  @override
  Future<List<Book>> recentlyAdded() async {
    // Newest *released* unread chapters across the library. Ordering by when
    // Suwayomi fetched them (FETCHED_AT) put a whole back-catalogue at the top
    // the moment a series was added, so one series filled the list.
    if (await isMember) {
      return [
        for (final n in (await _memberChapters()).where((n) => n['isRead'] != true).take(40))
          _bookFromJson(n),
      ];
    }
    final data = await _gql(
      '{ chapters(filter: {inLibrary: {equalTo: true}, isRead: {equalTo: false}}, '
      'order: [{by: UPLOAD_DATE, byType: DESC}], first: 40) { '
      'nodes { id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder } } }',
    );
    final nodes = data['chapters']['nodes'] as List;
    return nodes.map((e) => _bookFromJson(e)).toList();
  }

  // ---------------------------------------------------------------------
  // Updates (plan item 4)
  // ---------------------------------------------------------------------

  /// The newest released chapters of manga you have started or finished
  /// (at least one chapter read), with their series titles. Newest first.
  /// The followed manga are picked first and the chapters asked for by id:
  /// filtering the newest chapters afterwards found nothing on a real
  /// library, where a freshly added back catalogue took every slot.
  Future<List<({Book book, String seriesTitle})>> recentUpdates({int first = 200}) async {
    if (await isMember) {
      final lib = await _memberLibrary();
      return [
        for (final n in await _memberChapters(startedOnly: true, first: first))
          (book: _bookFromJson(n), seriesTitle: lib[n['mangaId']]?.title ?? 'Untitled'),
      ];
    }
    final mangas = await _gql(
      '{ mangas(condition: {inLibrary: true}) { nodes { id title unreadCount chapters { totalCount } } } }',
    );
    final titles = {
      for (final m in (mangas['mangas']['nodes'] as List).cast<Map<String, dynamic>>())
        if (((m['chapters']?['totalCount'] as int?) ?? 0) - ((m['unreadCount'] as int?) ?? 0) > 0)
          m['id'] as int: m['title'] as String? ?? 'Untitled',
    };
    if (titles.isEmpty) return const [];
    final data = await _gql(
      'query(\$ids: [Int!]) { chapters(filter: {mangaId: {in: \$ids}}, '
      'order: [{by: UPLOAD_DATE, byType: DESC}], first: $first) { nodes { '
      'id name chapterNumber pageCount lastPageRead isRead mangaId sourceOrder uploadDate } } }',
      {'ids': titles.keys.toList()},
    );
    return [
      for (final n in (data['chapters']['nodes'] as List).cast<Map<String, dynamic>>())
        (book: _bookFromJson(n), seriesTitle: titles[n['mangaId']] ?? 'Untitled'),
    ];
  }

  /// When Suwayomi last checked the library's sources for new chapters.
  Future<DateTime?> lastUpdateCheck() async {
    final data = await _gql('{ lastUpdateTimestamp { timestamp } }');
    final ms = int.tryParse('${data['lastUpdateTimestamp']?['timestamp'] ?? ''}');
    return ms == null || ms == 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Asks Suwayomi to check every library title's source for new chapters.
  /// It runs on the server; follow it with [libraryUpdateProgress].
  Future<void> startLibraryUpdate() =>
      _gql('mutation { updateLibrary(input: {}) { clientMutationId } }');

  Future<({bool running, int done, int total})> libraryUpdateProgress() async {
    final data = await _gql(
        '{ libraryUpdateStatus { jobsInfo { isRunning finishedJobs totalJobs } } }');
    final j = data['libraryUpdateStatus']['jobsInfo'] as Map<String, dynamic>;
    return (
      running: j['isRunning'] as bool? ?? false,
      done: j['finishedJobs'] as int? ?? 0,
      total: j['totalJobs'] as int? ?? 0,
    );
  }

  /// Takes a series out of the Suwayomi library. It only stops being a library
  /// entry (so it leaves Library, updates and Continue reading); nothing is
  /// deleted from the source, and it can be added again from Browse sources.
  /// Suwayomi-specific - Komga and Kavita have no equivalent short of
  /// deleting files, which the app deliberately does not offer.
  Future<void> removeFromLibrary(String seriesId) async {
    if (await isMember) {
      await _members.remove(int.parse(seriesId));
      _memberLib?.remove(int.parse(seriesId));
      return;
    }
    await _gql(
      'mutation(\$id: Int!) { updateManga(input: {id: \$id, patch: {inLibrary: false}}) '
      '{ manga { id inLibrary } } }',
      {'id': int.parse(seriesId)},
    );
  }

  @override
  Future<List<Collection>> listCollections() async => const [];

  @override
  Future<List<ReadList>> listReadLists() async => const [];

  @override
  String thumbnailUrlForSeries(String seriesId) =>
      _coverOverrides[seriesId] ?? '${config.baseUrl}/api/v1/manga/$seriesId/thumbnail';

  @override
  String thumbnailUrlForBook(String bookId) =>
      thumbnailUrlForSeries(_chapterMangaId[bookId] ?? '');


  // ---------------------------------------------------------------------
  // Suwayomi-specific extensions used by the backup import flow (6f). Not
  // part of the generic ReaderBackend contract - only meaningful when the
  // active backend actually is a SuwayomiBackend, since "search an external
  // source and add it to the library" has no equivalent on Komga/Kavita.
  // ---------------------------------------------------------------------

  /// Every source Suwayomi has installed, for mapping a Paperback source to
  /// its Suwayomi equivalent.
  Future<List<({String id, String name, String lang})>> listInstalledSources() async {
    final data = await _gql('{ sources { nodes { id name lang } } }');
    final nodes = data['sources']['nodes'] as List;
    return nodes
        .map((e) => (
              id: '${e['id']}',
              name: e['name'] as String? ?? '',
              lang: e['lang'] as String? ?? '',
            ))
        .toList();
  }

  /// Searches one source's catalog directly (not the local library) - this
  /// is what lets backup import find a title's Suwayomi equivalent before
  /// it's ever been added.
  Future<List<({int id, String title, String url})>> searchSourceCatalog(
      String sourceId, String query) async {
    final data = await _gql(
      'mutation(\$source: LongString!, \$query: String!) { '
      'fetchSourceManga(input: {source: \$source, type: SEARCH, query: \$query, page: 1, filters: []}) { '
      'mangas { id title url } } }',
      {'source': sourceId, 'query': query},
    );
    final mangas = data['fetchSourceManga']['mangas'] as List;
    return mangas
        .map((e) => (
              id: e['id'] as int,
              title: e['title'] as String? ?? '',
              url: e['url'] as String? ?? '',
            ))
        .toList();
  }

  /// Browses one source's catalog for discovery (5g) - popular titles when
  /// [query] is empty (or its latest updates with [latest]), a search within
  /// the source otherwise. Covers reuse the same deterministic REST thumbnail
  /// path as library series ([thumbnailUrlForSeries]), so no extra GraphQL
  /// fields are needed.
  Future<({List<({int id, String title, String thumbnailUrl})> mangas, bool hasNext})>
      browseSource(String sourceId,
          {String query = '', int page = 1, bool latest = false}) async {
    final type = query.isNotEmpty ? 'SEARCH' : (latest ? 'LATEST' : 'POPULAR');
    final data = await _gql(
      'mutation(\$source: LongString!, \$query: String!, \$page: Int!) { '
      'fetchSourceManga(input: {source: \$source, type: $type, '
      'query: \$query, page: \$page, filters: []}) { mangas { id title } hasNextPage } }',
      {'source': sourceId, 'query': query, 'page': page},
    );
    final result = data['fetchSourceManga'] as Map<String, dynamic>;
    final mangas = (result['mangas'] as List)
        .map((e) => (
              id: e['id'] as int,
              title: e['title'] as String? ?? '',
              thumbnailUrl: thumbnailUrlForSeries('${e['id']}'),
            ))
        .toList();
    return (mangas: mangas, hasNext: result['hasNextPage'] as bool? ?? false);
  }

  /// The library reduced to title, genres and source - what taste is built
  /// from (see [Recommender]).
  Future<List<TasteTitle>> libraryTaste() async {
    final data = await _gql(
      '{ mangas(condition: {inLibrary: true}, first: 1000) { nodes { title genre sourceId } } }',
    );
    return (data['mangas']['nodes'] as List)
        .map((e) => TasteTitle(
              title: e['title'] as String? ?? '',
              genres: ((e['genre'] as List?) ?? const []).cast<String>(),
              sourceId: '${e['sourceId']}',
            ))
        .toList();
  }

  Future<List<String>> _mangaGenres(int id) async {
    final data = await _gql(
      'mutation(\$id: Int!) { fetchManga(input: {id: \$id}) { manga { genre } } }',
      {'id': id},
    );
    return ((data['fetchManga']['manga']['genre'] as List?) ?? const [])
        .cast<String>();
  }

  /// Details for the search preview sheet: description, genres, status and
  /// author, fetched from the source (a source listing carries only a title
  /// and cover).
  Future<({String description, List<String> genres, String status, String author})>
      mangaPreview(int id) async {
    final data = await _gql(
      'mutation(\$id: Int!) { fetchManga(input: {id: \$id}) { manga { description genre status author } } }',
      {'id': id},
    );
    final m = data['fetchManga']['manga'] as Map<String, dynamic>;
    return (
      description: (m['description'] as String? ?? '').trim(),
      genres: ((m['genre'] as List?) ?? const []).cast<String>(),
      status: m['status'] as String? ?? '',
      author: m['author'] as String? ?? '',
    );
  }

  /// How many chapters a source has for [id], and the newest one's name -
  /// separate from [mangaPreview] because it asks the source for the whole
  /// chapter list, which is slower.
  Future<({int count, String? latest})> chapterSummary(int id) async {
    final data = await _gql(
      'mutation(\$id: Int!) { fetchChapters(input: {mangaId: \$id}) { chapters { name chapterNumber } } }',
      {'id': id},
    );
    final chapters = (data['fetchChapters']['chapters'] as List).cast<Map<String, dynamic>>();
    if (chapters.isEmpty) return (count: 0, latest: null);
    chapters.sort((a, b) => ((a['chapterNumber'] as num?) ?? 0)
        .compareTo((b['chapterNumber'] as num?) ?? 0));
    return (count: chapters.length, latest: chapters.last['name'] as String?);
  }

  /// Popular titles from each of [sourceIds], with genres filled in (a source
  /// listing carries none, so each title costs one detail lookup, done a few
  /// at a time). A source that fails is skipped rather than failing the lot.
  Future<List<Candidate>> discoverCandidates(List<String> sourceIds,
      {int perSource = 15}) async {
    final out = <Candidate>[];
    // Sources in parallel (they are different sites), titles within one
    // source a few at a time so no single site is hammered.
    await Future.wait(sourceIds.map((sid) async {
      try {
        final page = await browseSource(sid);
        final picks = page.mangas.take(perSource).toList();
        for (var i = 0; i < picks.length; i += 5) {
          await Future.wait(picks.skip(i).take(5).map((m) async {
            try {
              out.add(Candidate(
                id: m.id,
                title: m.title,
                thumbnailUrl: m.thumbnailUrl,
                genres: await _mangaGenres(m.id),
                sourceId: sid,
              ));
            } catch (_) {
              // One title's details failing shouldn't lose the rest.
            }
          }));
        }
      } catch (_) {
        // Source down or unsupported: the others still count.
      }
    }));
    return out;
  }

  /// Returns the id of an existing category named [name], or creates one.
  Future<int> ensureCategory(String name) async {
    final data = await _gql('{ categories { nodes { id name } } }');
    final nodes = data['categories']['nodes'] as List;
    for (final n in nodes) {
      if (n['name'] == name) return n['id'] as int;
    }
    final created = await _gql(
      'mutation(\$name: String!) { createCategory(input: {name: \$name}) { category { id } } }',
      {'name': name},
    );
    return created['createCategory']['category']['id'] as int;
  }

  /// The category names [seriesId] is in (empty = Default).
  Future<List<String>> categoriesOf(String seriesId) async {
    final id = int.parse(seriesId);
    if (await isMember) return (await _memberLibrary(fresh: true))[id]?.categories ?? const [];
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { categories { nodes { name } } } }',
      {'id': id},
    );
    return [
      for (final c in data['manga']['categories']['nodes'] as List)
        if (c['name'] != 'Default') c['name'] as String,
    ];
  }

  /// Puts [seriesId] in exactly [names] (none = Default); missing ones are created.
  Future<void> setCategories(String seriesId, List<String> names) async {
    final id = int.parse(seriesId);
    if (await isMember) {
      final t = (await _memberLibrary(fresh: true))[id];
      if (t == null) return addToMemberLibrary(id, categories: names);
      final updated = MemberTitle(
        mangaId: t.mangaId,
        title: t.title,
        sourceId: t.sourceId,
        categories: names,
        readThrough: t.readThrough,
        readCount: t.readCount,
      );
      await _members.put(updated);
      _memberLib?[id] = updated;
      return;
    }
    final ids = [for (final n in names) await ensureCategory(n)];
    await _gql(
      'mutation(\$id: Int!, \$cats: [Int!]!) { updateMangaCategories(input: '
      '{id: \$id, patch: {clearCategories: true, addToCategories: \$cats}}) { manga { id } } }',
      {'id': id, 'cats': ids},
    );
  }

  /// Adds a manga (by its Suwayomi id, from [searchSourceCatalog]) to the
  /// library and assigns it to [categoryIds].
  Future<void> addToLibraryWithCategories(int mangaId, List<int> categoryIds) async {
    if (await isMember) return addToMemberLibrary(mangaId);
    await _gql(
      'mutation(\$id: Int!) { updateManga(input: {id: \$id, patch: {inLibrary: true}}) { manga { id } } }',
      {'id': mangaId},
    );
    if (categoryIds.isNotEmpty) {
      await _gql(
        'mutation(\$id: Int!, \$cats: [Int!]!) { '
        'updateMangaCategories(input: {id: \$id, patch: {addToCategories: \$cats}}) { manga { id } } }',
        {'id': mangaId, 'cats': categoryIds},
      );
    }
    // Otherwise it sits in the library with no chapters until Suwayomi's
    // next library update. Best effort - opening it retries (listBooks).
    try {
      await _fetchChaptersFromSource(mangaId);
    } catch (_) {}
  }

  Future<List<dynamic>> _fetchChaptersFromSource(int mangaId) async {
    final data = await _gql(
      'mutation(\$id: Int!) { fetchChapters(input: {mangaId: \$id}) { chapters { id chapterNumber } } }',
      {'id': mangaId},
    );
    return data['fetchChapters']['chapters'] as List;
  }

  /// Asks the source for [seriesId]'s current chapter list (new chapters
  /// included) and returns how many it has.
  Future<int> refreshChapters(String seriesId) async =>
      (await _fetchChaptersFromSource(int.parse(seriesId))).length;

  /// The source (extension) id a library title comes from.
  Future<String> sourceIdOf(String seriesId) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { sourceId } }',
      {'id': int.parse(seriesId)},
    );
    return '${data['manga']['sourceId']}';
  }

  /// Moves a library title to the same title on another source ([toId], from
  /// [searchSourceCatalog]): adds it with the old one's categories, marks the
  /// chapters read that were read before (matched by chapter number), then
  /// takes the old one out of the library. The old one isn't deleted, so it
  /// can be added back from its source.
  Future<void> migrate(String fromId, int toId) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { categories { nodes { id } } } }',
      {'id': int.parse(fromId)},
    );
    final categories = [
      for (final c in data['manga']['categories']['nodes'] as List)
        c['id'] as int,
    ];
    await addToLibraryWithCategories(toId, categories);
    await _copyProgress(int.parse(fromId), toId);
    await removeFromLibrary(fromId);
  }

  /// Adds [id] (found in search) to the library. If the same title is
  /// already there from another source, where you stand comes along, as in
  /// [migrate], instead of starting over. The other copy stays as it is.
  ///
  /// [categories] are names (none means Default); missing ones are created.
  /// Left null, a friend's copy keeps the other copy's categories.
  Future<void> addToLibraryKeepingProgress(int id, String title,
      {List<String>? categories}) async {
    final key = sameTitleKey(title);
    if (await isMember) {
      // Where they stand on another copy of the same title comes along.
      final copy = (await _memberLibrary(fresh: true))
          .values
          .where((t) => t.mangaId != id && sameTitleKey(t.title) == key)
          .fold<MemberTitle?>(null, (best, t) => best == null || t.readCount > best.readCount ? t : best);
      return addToMemberLibrary(id,
          categories: categories ?? copy?.categories ?? const [],
          readThrough: copy?.readThrough,
          readCount: copy?.readCount ?? 0);
    }
    await addToLibraryWithCategories(id, [
      for (final n in categories ?? const <String>[]) await ensureCategory(n),
    ]);
    final data = await _gql(
      '{ mangas(condition: {inLibrary: true}) { nodes { id title '
      'unreadCount chapters { totalCount } } } }',
    );
    // The copy you have read most of, if there is more than one.
    final copies = [
      for (final m in data['mangas']['nodes'] as List)
        if (m['id'] != id && sameTitleKey(m['title'] as String? ?? '') == key)
          (
            id: m['id'] as int,
            read: (m['chapters']['totalCount'] as int? ?? 0) -
                (m['unreadCount'] as int? ?? 0),
          ),
    ]..sort((a, b) => b.read.compareTo(a.read));
    if (copies.isNotEmpty) await _copyProgress(copies.first.id, id);
  }

  /// The source's own web pages for a chapter and its title, for sharing:
  /// anyone can open these, account or not. Null where the source doesn't
  /// give an address.
  Future<({String? chapter, String? series})> sourceLinks(String bookId) async {
    final data = await _gql(
      'query(\$id: Int!) { chapter(id: \$id) { url manga { url source { baseUrl } } } }',
      {'id': int.parse(bookId)},
    );
    final c = data['chapter'] as Map<String, dynamic>;
    final base = c['manga']['source']?['baseUrl'] as String?;
    return (
      chapter: sourceUrl(base, c['url'] as String?),
      series: sourceUrl(base, c['manga']['url'] as String?),
    );
  }

  /// Puts [fromId]'s read chapters and half-read page onto [toId]'s
  /// chapters (see [carryProgress]).
  Future<void> _copyProgress(int fromId, int toId) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { '
      'chapters { nodes { chapterNumber isRead lastPageRead } } } }',
      {'id': fromId},
    );
    final from = [
      for (final c in data['manga']['chapters']['nodes'] as List)
        (
          number: (c['chapterNumber'] as num).toDouble(),
          read: c['isRead'] == true,
          page: c['lastPageRead'] as int? ?? 0,
        ),
    ];
    if (!from.any((c) => c.read || c.page > 0)) return;
    final chapters = await _fetchChaptersFromSource(toId);
    final carried = carryProgress(from, [
      for (final c in chapters)
        (id: c['id'] as int, number: (c['chapterNumber'] as num).toDouble()),
    ]);
    await markChaptersRead(carried.read);
    for (final MapEntry(key: id, value: page) in carried.pages.entries) {
      await _gql(
        'mutation(\$id: Int!, \$page: Int!) { updateChapter(input: {id: \$id, patch: {lastPageRead: \$page}}) { chapter { id } } }',
        {'id': id, 'page': page},
      );
    }
  }

  /// Fetches the real chapter list for [mangaId] from its source (not the
  /// local cache) and returns id-by-chapter-number, so a caller can map
  /// Paperback's own chapter numbers onto Suwayomi's chapter ids.
  Future<Map<double, int>> fetchChapterIdsByNumber(int mangaId) async {
    await _gql(
      'mutation(\$id: Int!) { fetchMangaAndChapters(input: {id: \$id, fetchManga: false, fetchChapters: true}) { manga { id } } }',
      {'id': mangaId},
    );
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { chapters { nodes { id chapterNumber } } } }',
      {'id': mangaId},
    );
    final nodes = data['manga']['chapters']['nodes'] as List;
    final byNumber = <double, int>{};
    for (final n in nodes) {
      final chapNum = (n['chapterNumber'] as num).toDouble();
      byNumber[chapNum] = n['id'] as int;
    }
    return byNumber;
  }

  // ---------------------------------------------------------------------
  // Linked backup sources (plan item 1): the same title on other extensions,
  // kept in the main series' meta and used when the main source can't load
  // a chapter. Linked titles are fetched but never added to the library, so
  // nothing shows up twice.
  // ---------------------------------------------------------------------

  /// The backup sources linked to [seriesId], in fallback order.
  Future<List<int>> linkedSourceIds(String seriesId) async =>
      parseLinkedIds((await _meta(seriesId))[linkedSourcesMetaKey]);

  Future<void> setLinkedSourceIds(String seriesId, List<int> ids) => ids.isEmpty
      ? _deleteMeta(seriesId, linkedSourcesMetaKey)
      : _setMeta(seriesId, linkedSourcesMetaKey, jsonEncode(ids));

  Future<Map<String, String>> _meta(String seriesId) async {
    final data = await _gql(
      'query(\$id: Int!) { manga(id: \$id) { meta { key value } } }',
      {'id': int.parse(seriesId)},
    );
    return metaMap(data['manga']['meta']);
  }

  Future<void> _setMeta(String seriesId, String key, String value) => _gql(
        'mutation(\$id: Int!, \$key: String!, \$value: String!) { '
        'setMangaMeta(input: {meta: {mangaId: \$id, key: \$key, value: \$value}}) { clientMutationId } }',
        {'id': int.parse(seriesId), 'key': key, 'value': value},
      );

  Future<void> _deleteMeta(String seriesId, String key) => _gql(
        'mutation(\$id: Int!, \$key: String!) { '
        'deleteMangaMeta(input: {mangaId: \$id, key: \$key}) { clientMutationId } }',
        {'id': int.parse(seriesId), 'key': key},
      );

  // ---------------------------------------------------------------------
  // Refresh cover & details (plan item 2). Kept in manga meta and shared by
  // every app user; only the owner is offered the sheet.
  // ---------------------------------------------------------------------

  @override
  bool get supportsBanner => true;

  @override
  Future<void> applyMetadata(String seriesId, MetadataUpdate update) async {
    final cover = update.coverUrl;
    if (cover != null) {
      await _setMeta(seriesId, coverMetaKey, cover);
      _coverOverrides[seriesId] = cover;
    }
    final banner = update.bannerUrl;
    if (banner != null) await _setMeta(seriesId, bannerMetaKey, banner);
    if (update.summary != null || update.genres != null || update.status != null) {
      final old = parseDetailsOverride((await _meta(seriesId))[detailsMetaKey]);
      await _setMeta(seriesId, detailsMetaKey, jsonEncode({
        'summary': ?(update.summary ?? old.summary),
        'genres': ?(update.genres ?? old.genres),
        'status': ?(update.status?.name ?? old.status),
      }));
    }
  }

  /// Drops the picked cover and banner and asks the source for its own
  /// cover again.
  Future<void> resetCover(String seriesId) async {
    await _deleteMeta(seriesId, coverMetaKey);
    await _deleteMeta(seriesId, bannerMetaKey);
    _coverOverrides.remove(seriesId);
    try {
      await _gql(
        'mutation(\$id: Int!) { fetchManga(input: {id: \$id}) { manga { id } } }',
        {'id': int.parse(seriesId)},
      );
    } catch (_) {
      // The source is down; its last cover stays.
    }
  }

  /// Adds [linkedId] as a backup for [seriesId], fetches its chapter list
  /// (so a fallback doesn't start from nothing) and puts it in its ranked
  /// place among the backups.
  Future<void> linkSource(String seriesId, int linkedId) async {
    final ids = await linkedSourceIds(seriesId);
    if ('$linkedId' == seriesId || ids.contains(linkedId)) return;
    await setLinkedSourceIds(seriesId, [...ids, linkedId]);
    try {
      await _fetchChaptersFromSource(linkedId);
    } catch (_) {
      // Its site is down right now; the fallback fetches again when needed.
    }
    await rankBackups(seriesId);
  }

  /// Copies the owner marked as well translated (see [SourceStrength]).
  Future<Set<int>> goodTranslations(String seriesId) async =>
      parseLinkedIds((await _meta(seriesId))[goodTranslationMetaKey]).toSet();

  Future<void> setGoodTranslation(String seriesId, int copyId, bool good) async {
    final marked = await goodTranslations(seriesId);
    good ? marked.add(copyId) : marked.remove(copyId);
    marked.isEmpty
        ? await _deleteMeta(seriesId, goodTranslationMetaKey)
        : await _setMeta(seriesId, goodTranslationMetaKey, jsonEncode(marked.toList()));
  }

  /// Puts the backups with the most strengths first (ties keep their order)
  /// and saves that as the fallback order. The main source stays as it is:
  /// switching it moves the series in the library, which the owner decides.
  Future<void> rankBackups(String seriesId) async {
    final copies = await sourceCopies(seriesId);
    final backups = copies.skip(1).toList();
    if (backups.length < 2) return;
    final strengths = sourceStrengths([for (final c in copies) c.stats]).skip(1).toList();
    await setLinkedSourceIds(
        seriesId, rankByStrength([for (final b in backups) b.id], strengths));
  }

  Future<void> unlinkSource(String seriesId, int linkedId) async {
    final ids = await linkedSourceIds(seriesId);
    await setLinkedSourceIds(seriesId, [...ids.where((i) => i != linkedId)]);
  }

  /// [seriesId] and its backups as stored on the server: source, chapter
  /// count, newest chapter and the stats they are ranked on. Nothing is
  /// fetched from the sites, so this is quick; it is as of each title's
  /// last fetch.
  Future<List<SourceCopy>> sourceCopies(String seriesId) async {
    final meta = await _meta(seriesId);
    final ids = [int.parse(seriesId), ...parseLinkedIds(meta[linkedSourcesMetaKey])];
    final good = parseLinkedIds(meta[goodTranslationMetaKey]).toSet();
    return Future.wait(ids.map((id) async {
      try {
        final data = await _gql(
          'query(\$id: Int!) { manga(id: \$id) { id title source { displayName } '
          'chapters { totalCount nodes { chapterNumber uploadDate } } '
          'highestNumberedChapter { name } } }',
          {'id': id},
        );
        final m = data['manga'] as Map<String, dynamic>;
        return (
          id: id,
          title: m['title'] as String? ?? '',
          source: m['source']?['displayName'] as String? ?? 'Unknown source',
          chapters: m['chapters']?['totalCount'] as int? ?? 0,
          newest: m['highestNumberedChapter']?['name'] as String?,
          stats: CopyStats.fromChapters(
            [
              for (final c in (m['chapters']?['nodes'] as List?) ?? const [])
                (
                  (c['chapterNumber'] as num?)?.toDouble() ?? -1,
                  int.tryParse('${c['uploadDate'] ?? ''}') ?? 0,
                ),
            ],
            goodTranslation: good.contains(id),
          ),
        );
      } catch (_) {
        // A linked title the server no longer knows (its extension was
        // removed): still listed, so it can be unlinked.
        return (
          id: id,
          title: '',
          source: 'Unavailable',
          chapters: 0,
          newest: null,
          stats: const CopyStats(newestNumber: 0, newestUpload: null, gaps: 0),
        );
      }
    }));
  }

  /// The same chapter as [main] on the first backup source that has it,
  /// with the names of both sources for the reader's banner. Null when the
  /// series has no backups or none of them has this chapter number.
  /// Backups [skip] says no to (switched off by this account) are passed over.
  Future<({Book book, String source, String? mainSource})?> fallbackFor(Book main,
      {bool Function(String seriesId, int backupId)? skip}) async {
    final ids = [
      for (final id in await linkedSourceIds(main.seriesId))
        if (skip == null || !skip(main.seriesId, id)) id,
    ];
    if (ids.isEmpty) return null;
    final hit = await findFallbackChapter(ids, main.number, fetchChapterIdsByNumber);
    if (hit == null) return null;
    final book = await getBook('${hit.chapterId}');
    if (book.pageCount == 0) return null;
    Future<String?> sourceOf(int id) async {
      try {
        final data = await _gql(
          'query(\$id: Int!) { manga(id: \$id) { source { displayName } } }',
          {'id': id},
        );
        return data['manga']['source']?['displayName'] as String?;
      } catch (_) {
        return null;
      }
    }

    return (
      book: book,
      source: await sourceOf(hit.mangaId) ?? 'another source',
      mainSource: await sourceOf(int.parse(main.seriesId)),
    );
  }

  /// Swaps the main source: migrates [fromId] to the backup [toId] (read
  /// chapters and categories come along) and carries the backup list over,
  /// with the old main as the first backup. Returns the new series id.
  Future<String> makeMain(String fromId, int toId) async {
    final links = await linkedSourceIds(fromId);
    final good = await goodTranslations(fromId);
    await migrate(fromId, toId);
    await setLinkedSourceIds(
        '$toId', [int.parse(fromId), ...links.where((i) => i != toId)]);
    await setLinkedSourceIds(fromId, const []);
    if (good.isNotEmpty) {
      await _setMeta('$toId', goodTranslationMetaKey, jsonEncode(good.toList()));
      await _deleteMeta(fromId, goodTranslationMetaKey);
    }
    return '$toId';
  }

  /// Marks a batch of chapters read, chunked to keep individual mutations
  /// small.
  Future<void> markChaptersRead(List<int> chapterIds) async {
    if (await isMember) {
      await _members.saveProgress([
        for (final id in chapterIds)
          if (_chapterMangaId['$id'] case final manga?)
            (chapterId: id, mangaId: int.parse(manga), page: 0, read: true),
      ]);
      return;
    }
    for (var i = 0; i < chapterIds.length; i += 200) {
      final batch = chapterIds.skip(i).take(200).toList();
      await _gql(
        'mutation(\$ids: [Int!]!) { updateChapters(input: {ids: \$ids, patch: {isRead: true}}) { chapters { id } } }',
        {'ids': batch},
      );
    }
  }
}

/// Library nodes (with [SuwayomiBackend._libraryFields]) in [sort] order:
/// titles A-Z, dates newest first. Titles never read sink to the bottom of
/// "Last read", A-Z among themselves.
List<Map<String, dynamic>> sortLibraryNodes(List<dynamic> nodes, SeriesSort sort) {
  int time(Object? v) => int.tryParse('${v ?? ''}') ?? 0;
  int key(Map<String, dynamic> e) => switch (sort) {
        SeriesSort.lastRead => time(e['latestReadChapter']?['lastReadAt']),
        SeriesSort.dateAdded => time(e['inLibraryAt']),
        SeriesSort.dateUpdated ||
        SeriesSort.releaseDate =>
          time(e['latestUploadedChapter']?['uploadDate']),
        SeriesSort.title => 0,
      };
  String title(Map<String, dynamic> e) => '${e['title'] ?? ''}'.toLowerCase();
  return nodes.cast<Map<String, dynamic>>().toList()
    ..sort((a, b) {
      final byKey = key(b).compareTo(key(a));
      return byKey != 0 ? byKey : title(a).compareTo(title(b));
    });
}
