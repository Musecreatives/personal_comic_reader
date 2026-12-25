import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../app/design_tokens.dart';
import '../home/home_feed.dart';
import '../../app/motion.dart';
import '../../app/providers.dart';
import '../../backends/suwayomi/suwayomi_backend.dart';
import '../../core/backend/models.dart';
import '../../core/downloads/download_manager.dart';
import '../../core/backend/reader_backend.dart';
import '../../core/history/history_entry.dart';
import '../../core/history/history_store.dart';
import '../../core/reader/page_cache.dart';
import '../../core/reader/progress_sync.dart';
import '../../core/reader/reader_settings.dart';
import '../../core/reader/reader_settings_store.dart';
import '../../core/sources/linked_sources.dart';
import '../../core/panels/panel_detector.dart';
import '../../core/stats/reading_stats_store.dart';
import '../shared/back_button.dart';
import '../shared/error_state.dart';
import 'widgets/chapter_panel.dart';
import 'widgets/double_page_view.dart';
import 'widgets/edge_swipe.dart';
import 'widgets/panel_zoom_view.dart';
import 'widgets/reader_overlay.dart';
import 'widgets/reader_settings_sheet.dart';
import 'widgets/share_pages_sheet.dart';
import 'widgets/single_page_view.dart';
import 'widgets/vertical_page_view.dart';

/// Where a book opens. [requested] comes from history or the now-reading
/// pill, [saved] from the server. History is only written when the reader
/// closes, so it can be behind the server (app killed mid-read) and the
/// server behind history (update still queued offline): the further of the
/// two wins. Going back a chapter requests its last page, which still wins.
int resumePage(
  int? requested,
  int? saved,
  int pageCount, {
  bool completed = false,
}) {
  if (pageCount <= 0) return 0;
  // A finished chapter's saved page is its last one; reopening it means
  // reading it again, unless a page was asked for (going back a chapter).
  final page = completed
      ? requested ?? 0
      : math.max(requested ?? 0, saved ?? 0);
  return page.clamp(0, pageCount - 1);
}

class ReaderScreen extends ConsumerWidget {
  final String bookId;
  final int? initialPage;

  const ReaderScreen({super.key, required this.bookId, this.initialPage});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final backendAsync = ref.watch(activeBackendProvider);
    return backendAsync.when(
      loading: () => const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (e, st) => Scaffold(
        backgroundColor: Colors.black,
        body: AppErrorState(
          error: e,
          onRetry: () => ref.invalidate(activeBackendProvider),
        ),
      ),
      data: (backend) {
        if (backend == null) {
          return const Scaffold(
            backgroundColor: Colors.black,
            body: Center(child: Text('No server')),
          );
        }
        return _ReaderLoader(
          backend: backend,
          bookId: bookId,
          initialPage: initialPage,
        );
      },
    );
  }
}

class _ReaderLoader extends ConsumerStatefulWidget {
  final ReaderBackend backend;
  final String bookId;
  final int? initialPage;

  const _ReaderLoader({
    required this.backend,
    required this.bookId,
    this.initialPage,
  });

  @override
  ConsumerState<_ReaderLoader> createState() => _ReaderLoaderState();
}

class _ReaderLoaderState extends ConsumerState<_ReaderLoader> {
  late Future<(Book, List<Book>)> _future;

  // Backup-source fallback (Suwayomi only): when a page of the main chapter
  // still fails after the page cache's retry, the same chapter number is
  // read from the first linked source that has it. Tried once per chapter.
  Book? _main;
  ({Book book, String source, String? mainSource})? _fallback;
  int? _fallbackPage;
  bool _triedFallback = false;
  StreamSubscription<({String bookId, int pageIndex})>? _failures;

  @override
  void initState() {
    super.initState();
    _future = _load();
    if (widget.backend is SuwayomiBackend) {
      _failures = ref.read(pageCacheProvider).failures.listen(_onPageFailed);
    }
  }

  @override
  void dispose() {
    _failures?.cancel();
    super.dispose();
  }

  Future<(Book, List<Book>)> _load() async {
    final snapshot = ref.read(offlineSnapshotProvider);
    final book = await snapshot.getBook(widget.backend, widget.bookId);
    final books = await snapshot.listBooks(widget.backend, book.seriesId);
    _main = book;
    await _openDownloadedCopy(book);
    return (book, books);
  }

  /// A chapter downloaded from a backup source (its own source failed at
  /// download time) opens on that copy, whose pages are on the device.
  Future<void> _openDownloadedCopy(Book main) async {
    final backend = widget.backend;
    if (backend is! SuwayomiBackend) return;
    final downloads = ref.read(downloadStoreProvider);
    final task = downloads.getTask(main.id);
    final source = task?.sourceBookId;
    if (task == null || source == null) return;
    Book copy;
    try {
      copy = await ref.read(offlineSnapshotProvider).getBook(backend, source);
    } catch (_) {
      // The copy is gone from the server; read the main source as usual.
      if (!downloads.hasPage(source, 0)) return;
      // Offline: its pages are here, which is all the reader needs.
      copy = Book(
        id: source,
        seriesId: main.seriesId,
        title: main.title,
        number: main.number,
        pageCount: task.totalPages,
        completed: main.completed,
      );
    }
    _fallback = (
      book: copy,
      source: 'the downloaded backup copy',
      mainSource: null,
    );
    _triedFallback = true;
  }

  Future<void> _onPageFailed(({String bookId, int pageIndex}) failure) async {
    final main = _main;
    if (main == null || failure.bookId != main.id || _triedFallback) return;
    _triedFallback = true;
    try {
      final found = await (widget.backend as SuwayomiBackend).fallbackFor(main,
          skip: ref.read(skippedBackupsStoreProvider).isSkipped);
      if (found != null && mounted) {
        setState(() {
          _fallback = found;
          _fallbackPage = failure.pageIndex;
        });
      }
    } catch (_) {
      // No backup answered either; the page keeps its Retry button.
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(Book, List<Book>)>(
      future: _future,
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          if (snapshot.hasError) {
            return Scaffold(
              backgroundColor: Colors.black,
              body: AppErrorState(
                error: snapshot.error!,
                onRetry: () => setState(() => _future = _load()),
              ),
            );
          }
          return const Scaffold(
            backgroundColor: Colors.black,
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final (book, seriesBooks) = snapshot.data!;
        final fallback = _fallback;
        if (fallback != null) {
          return _ReaderBody(
            key: ValueKey(fallback.book.id),
            backend: widget.backend,
            book: fallback.book,
            mainBook: book,
            fallbackNote: fallback.mainSource == null
                ? 'Reading from ${fallback.source}'
                : 'Reading from ${fallback.source}. '
                    "${fallback.mainSource} couldn't load this chapter.",
            seriesBooks: seriesBooks,
            initialPage: _fallbackPage,
          );
        }
        return _ReaderBody(
          key: ValueKey(book.id),
          backend: widget.backend,
          book: book,
          seriesBooks: seriesBooks,
          initialPage: widget.initialPage,
        );
      },
    );
  }
}

class _ReaderBody extends ConsumerStatefulWidget {
  final ReaderBackend backend;

  /// The chapter whose pages are shown.
  final Book book;

  /// Set when [book] is a backup source's copy: the series' own chapter,
  /// which progress, history, settings and chapter navigation belong to.
  final Book? mainBook;
  final String? fallbackNote;
  final List<Book> seriesBooks;
  final int? initialPage;

  const _ReaderBody({
    super.key,
    required this.backend,
    required this.book,
    required this.seriesBooks,
    this.mainBook,
    this.fallbackNote,
    this.initialPage,
  });

  @override
  ConsumerState<_ReaderBody> createState() => _ReaderBodyState();
}

class _ReaderBodyState extends ConsumerState<_ReaderBody>
    with WidgetsBindingObserver {
  final _singleKey = GlobalKey<SinglePageViewState>();
  final _doubleKey = GlobalKey<DoublePageViewState>();
  final _verticalKey = GlobalKey<VerticalPageViewState>();
  final _pagerBoundary = GlobalKey();

  late ReaderSettings _settings;
  late bool _remember;
  late int _currentPage;
  bool _overlayVisible = false;
  bool _showEndCard = false;

  // Desktop/tablet: chapter panel, and chrome that follows the mouse.
  static const _wideBreakpoint = 900.0;
  final _focus = FocusNode();
  bool _panelOpen = false;
  bool _hoverShown = false;
  Timer? _hideTimer;

  // The "reading from a backup source" banner: shown on arrival, gone after
  // a few seconds or a tap.
  late bool _noteVisible = widget.fallbackNote != null;
  Timer? _noteTimer;

  // What a quick toggle just set ("Reading mode: Webtoon"), shown briefly
  // so a tap on an unlabelled icon says what it did.
  String _hint = '';
  bool _hintShown = false;
  Timer? _hintTimer;

  // Experimental smart panel view (single-page mode only).
  bool _panelModeActive = false;
  bool _panelLoading = false;
  Uint8List? _panelPageBytes;
  List<PanelRect>? _panelRects;
  int _panelIndex = 0;

  final Set<int> _seenPages = {};

  /// Set once the reader ran off the end. In Webtoon the page at the top of
  /// the screen may never be the last one, so without this, leaving for the
  /// next chapter sent "not finished" right after "finished" and whichever
  /// reached the server last won.
  bool _finished = false;
  bool _completedAt(int page) =>
      _finished || page >= widget.book.pageCount - 1;
  late DateTime _sessionStart;

  // Read once up front: dispose() checkpoints the session, and Riverpod
  // forbids touching ref once the widget is being disposed.
  late final ReaderSettingsStore _settingsStore =
      ref.read(readerSettingsStoreProvider);
  late final ProgressSync _progressSync = ref.read(progressSyncProvider);
  late final PageCache _pageCache = ref.read(pageCacheProvider);
  late final ReadingStatsStore _statsStore =
      ref.read(readingStatsStoreProvider);
  late final HistoryStore _historyStore = ref.read(historyStoreProvider);
  late final DownloadManager _downloads = ref.read(downloadManagerProvider);
  late final StateController<int> _historyRevision =
      ref.read(historyRevisionProvider.notifier);

  @override
  void initState() {
    super.initState();
    // Force the lazy fields while ref is still usable.
    _progressSync;
    _statsStore;
    _historyStore;
    _historyRevision;
    WidgetsBinding.instance.addObserver(this);
    _settings = _settingsStore.effective(_main.seriesId);
    _remember = _settingsStore.hasOverride(_main.seriesId);
    _currentPage = resumePage(
      widget.initialPage,
      widget.book.readProgressPage,
      widget.book.pageCount,
      completed: _main.completed,
    );
    _sessionStart = DateTime.now();
    _seenPages.add(_currentPage);
    _applyWakelock();
    _openReaders++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyOrientation();
    });
    if (_noteVisible) {
      _noteTimer = Timer(const Duration(seconds: 8), () {
        if (mounted) setState(() => _noteVisible = false);
      });
    }
    _pageCache.prefetch(
      widget.backend,
      widget.book.id,
      _currentPage + 1,
      widget.book.pageCount,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _noteTimer?.cancel();
    _hintTimer?.cancel();
    _focus.dispose();
    WakelockPlus.disable();
    // The next chapter's reader is built before this one goes; leave its
    // landscape lock alone.
    if (--_openReaders == 0) SystemChrome.setPreferredOrientations(const []);
    _checkpointSession();
    if (_completedAt(_currentPage)) {
      unawaited(_downloads.finishedReading(_main.id));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Progress/stats/history used to only get written in dispose(), which
    // assumes a clean Flutter widget unmount - but a backgrounded mobile
    // PWA is routinely suspended or killed by the OS without ever tearing
    // the widget tree down, silently losing the whole session. Checkpoint
    // on every pause/inactive/detach too, not just a real close, so
    // nothing depends on the app being allowed to exit gracefully.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _checkpointSession();
    }
  }

  /// Writes progress/stats/history for however much of the session has
  /// happened since the last checkpoint, then resets the session clock so
  /// a later checkpoint (dispose, or another backgrounding) only counts
  /// the time since *this* checkpoint - otherwise calling this more than
  /// once per session would double-count reading time.
  /// Opening a chapter already marked read (to look back at a page) must not
  /// mark it unread: Suwayomi takes `isRead: false` and Komga an earlier
  /// page as "in progress again". Only finishing it again is sent.
  bool _wouldUnread(bool completed) => _main.completed && !completed;

  /// The series' own chapter. Differs from widget.book only while a backup
  /// source is serving the pages; everything that belongs to the series
  /// (progress, history, settings, next/previous) uses this one.
  Book get _main => widget.mainBook ?? widget.book;

  /// [page] of the shown chapter as a page of [_main].
  int _mainPage(int page) => widget.mainBook == null
      ? page
      : mapFallbackPage(page, widget.book.pageCount, _main.pageCount);

  void _checkpointSession() {
    final completed = _completedAt(_currentPage);
    if (!_wouldUnread(completed)) {
      _progressSync.sendNow(
        widget.backend,
        _main.id,
        page: _mainPage(_currentPage),
        completed: completed,
      );
    }
    final elapsed = DateTime.now().difference(_sessionStart).inSeconds;
    if (elapsed > 0) {
      _statsStore.recordSeconds(elapsed);
      _sessionStart = DateTime.now();
    }
    // Only log a session that actually turned a page - opening a book and
    // immediately backing out shouldn't clutter history.
    if (_seenPages.length > 1 || completed) {
      _historyStore.record(
        HistoryEntry(
          serverId: widget.backend.config.id,
          serverKey: widget.backend.config.portableKey,
          bookId: _main.id,
          seriesId: _main.seriesId,
          bookTitle: _main.title,
          bookNumber: _main.number,
          pageCount: widget.mainBook == null ? widget.book.pageCount : _main.pageCount,
          lastPage: _mainPage(_currentPage),
          completed: completed,
          timestamp: DateTime.now(),
        ),
      );
      // Deferred: bumping it during dispose would rebuild listeners while
      // the widget tree is locked.
      scheduleMicrotask(() => _historyRevision.state++);
    }
  }

  void _applyWakelock() {
    if (_settings.keepScreenOn) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
  }

  void _onPageChanged(int page) {
    setState(() => _currentPage = page);
    final completed = _completedAt(page);
    if (!_wouldUnread(completed)) {
      _progressSync.scheduleUpdate(
        widget.backend,
        _main.id,
        page: _mainPage(page),
        completed: completed,
      );
    }
    _pageCache.prefetch(
      widget.backend,
      widget.book.id,
      page + 1,
      widget.book.pageCount,
    );
    // Near the end, warm the next chapter's opening pages on disk so it
    // opens instantly. Its page count may be unknown (0) before Suwayomi
    // has fetched it; its first 3 pages exist either way, and a miss is
    // swallowed.
    final next = _nextBook;
    if (next != null && page >= widget.book.pageCount - 3) {
      _pageCache.prefetch(
        widget.backend,
        next.id,
        0,
        next.pageCount > 0 ? next.pageCount : 3,
      );
    }
    if (_seenPages.add(page)) {
      _statsStore.recordPages(1);
    }
  }

  void _toggleOverlay() {
    // A tap pins the chrome: it stays until tapped away, not on a timer.
    _hideTimer?.cancel();
    _hoverShown = false;
    setState(() => _overlayVisible = !_overlayVisible);
  }

  /// With a mouse the chrome follows the pointer: it appears on movement and
  /// tucks away after a moment of stillness, unless a tap pinned it.
  void _onHover(PointerHoverEvent e) {
    if (_panelModeActive) return;
    if (!_overlayVisible) {
      _hoverShown = true;
      setState(() => _overlayVisible = true);
    }
    if (!_hoverShown) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _hoverShown) {
        _hoverShown = false;
        setState(() => _overlayVisible = false);
      }
    });
  }

  void _togglePanel() => setState(() => _panelOpen = !_panelOpen);

  // Falls back to this book's series when the reader was the screen the app
  // reopened on, so there's nothing underneath to pop back to.
  void _close() => context.popOrHome(
      fallback: '/series/${Uri.encodeComponent(_main.seriesId)}');

  Future<void> _openContextMenu(Offset at) async {
    final size = MediaQuery.sizeOf(context);
    PopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      String key,
      VoidCallback run,
    ) {
      return PopupMenuItem<VoidCallback>(
        value: run,
        height: 40,
        child: Row(
          children: [
            Icon(icon, size: 17, color: AppColors.text60),
            const SizedBox(width: 12),
            Expanded(child: Text(label, style: AppText.body(size: 14))),
            const SizedBox(width: 20),
            Text(key, style: AppText.mono(size: 10)),
          ],
        ),
      );
    }

    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromLTRB(
        at.dx,
        at.dy,
        size.width - at.dx,
        size.height - at.dy,
      ),
      color: AppColors.card,
      elevation: 12,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: AppColors.borderStrong),
      ),
      items: [
        item(Icons.list_rounded, 'Chapters', 'C', _togglePanel),
        if (_nextBook != null)
          item(
            Icons.skip_next_rounded,
            'Next chapter',
            ']',
            () => _goToBook(_nextBook!.id),
          ),
        if (_previousBook != null)
          item(
            Icons.skip_previous_rounded,
            'Previous chapter',
            '[',
            () => _goToBook(_previousBook!.id),
          ),
        const PopupMenuDivider(height: 8),
        item(
          Icons.view_carousel_outlined,
          'Change reading mode',
          'M',
          _cycleMode,
        ),
        item(Icons.swap_horiz_rounded, 'Flip direction', 'D', _toggleDirection),
        item(Icons.tune_rounded, 'Reader settings', '', _openSettingsSheet),
        const PopupMenuDivider(height: 8),
        item(Icons.close_rounded, 'Close reader', 'Esc', _close),
      ],
    );
    if (mounted) run?.call();
  }

  /// Share pages with their title, chapter and source, or save them (or,
  /// in panel mode, the panel on screen) to Photos.
  Future<void> _openShareSheet() async {
    final rects = _panelRects;
    final bytes = _panelPageBytes;
    final screen = await captureView(_pagerBoundary);
    if (!mounted) return;
    await showSharePagesSheet(
      context,
      backend: widget.backend,
      pageCache: _pageCache,
      book: widget.book,
      main: _main,
      currentPage: _currentPage,
      screen: screen,
      panel: _panelModeActive && rects != null && bytes != null &&
              _panelIndex < rects.length
          ? (page: bytes, rect: rects[_panelIndex])
          : null,
    );
  }

  Future<void> _togglePanelMode() async {
    if (_panelModeActive) {
      setState(() => _panelModeActive = false);
      _showHint('Panel mode: Off');
      return;
    }
    if (_panelLoading) return;
    setState(() => _panelLoading = true);
    try {
      final bytes = await _pageCache.getPage(
        widget.backend,
        widget.book.id,
        _currentPage,
      );
      final panels = await detectPanels(
        bytes,
        rtl: _settings.direction == ReadingDirection.rtl,
      );
      if (!mounted) return;
      setState(() {
        _panelPageBytes = bytes;
        _panelRects = panels;
        _panelIndex = 0;
        _panelModeActive = true;
        _panelLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _panelLoading = false);
    }
    _showHint(_panelModeActive ? 'Panel mode: On' : "Panel mode: couldn't find panels");
  }

  void _showHint(String text) {
    if (!mounted) return;
    _hintTimer?.cancel();
    setState(() {
      _hint = text;
      _hintShown = true;
    });
    _hintTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _hintShown = false);
    });
  }

  void _seek(int page) {
    switch (_settings.mode) {
      case ReaderMode.single:
        _singleKey.currentState?.jumpTo(page);
      case ReaderMode.double:
        _doubleKey.currentState?.jumpTo(page);
      case ReaderMode.verticalContinuous:
        _verticalKey.currentState?.jumpTo(page);
    }
    _onPageChanged(page);
  }

  void _updateSettings(ReaderSettings settings) {
    setState(() => _settings = settings);
    _applyWakelock();
    _applyOrientation();
    _persistSettings();
  }

  /// Double page wants landscape. Tablets are turned for the reader; phones,
  /// and iPads in split-screen (where iOS ignores the lock), get asked.
  void _applyOrientation() {
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    SystemChrome.setPreferredOrientations(
      _settings.mode == ReaderMode.double && tablet
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [],
    );
  }

  bool _rotateDismissed = false;
  static int _openReaders = 0;

  void _persistSettings() {
    if (_remember) {
      _settingsStore.setForSeries(_main.seriesId, _settings);
    } else {
      _settingsStore.setGlobal(_settings);
    }
  }

  void _onRememberChanged(bool remember) {
    setState(() => _remember = remember);
    if (remember) {
      _settingsStore.setForSeries(_main.seriesId, _settings);
    } else {
      _settingsStore.clearForSeries(_main.seriesId);
      _settingsStore.setGlobal(_settings);
    }
  }

  void _cycleMode() {
    final modes = ReaderMode.values;
    final next = modes[(modes.indexOf(_settings.mode) + 1) % modes.length];
    _updateSettings(_settings.copyWith(mode: next));
    _showHint('Reading mode: ${next.label}');
  }

  void _toggleDirection() {
    _updateSettings(
      _settings.copyWith(
        direction: _settings.direction == ReadingDirection.ltr
            ? ReadingDirection.rtl
            : ReadingDirection.ltr,
      ),
    );
    _showHint('Direction: ${_settings.direction.label}');
  }

  void _openSettingsSheet() {
    ReaderSettingsSheet.show(
      context,
      settings: _settings,
      rememberForSeries: _remember,
      onChanged: _updateSettings,
      onRememberChanged: _onRememberChanged,
    );
  }

  /// The chapter lists follow the "Newest chapters first" setting; next and
  /// previous keep reading order.
  List<Book> get _listedBooks => ref.read(chaptersNewestFirstProvider)
      ? widget.seriesBooks.reversed.toList()
      : widget.seriesBooks;

  Book? get _nextBook {
    final i = widget.seriesBooks.indexWhere((b) => b.id == _main.id);
    if (i < 0 || i + 1 >= widget.seriesBooks.length) return null;
    return widget.seriesBooks[i + 1];
  }

  Book? get _previousBook {
    final i = widget.seriesBooks.indexWhere((b) => b.id == _main.id);
    if (i <= 0) return null;
    return widget.seriesBooks[i - 1];
  }

  void _goToBook(String bookId, {int? page}) {
    context.pushReplacement(
      '/read/${Uri.encodeComponent(bookId)}${page == null ? '' : '?page=$page'}',
    );
  }

  Future<void> _markBooksRead(Iterable<Book> books) async {
    for (final b in books) {
      await widget.backend.updateProgress(
        b.id,
        page: b.pageCount - 1,
        completed: true,
      );
    }
  }

  Future<void> _downloadBooks(Iterable<Book> books) async {
    final manager = ref.read(downloadManagerProvider);
    await manager.enqueueBooks(
      widget.backend,
      books.toList(),
      _main.seriesId,
      _main.title,
    );
  }

  Future<void> _deleteBooks(Iterable<Book> books) async {
    final manager = ref.read(downloadManagerProvider);
    for (final b in books) {
      await manager.cancel(b.id);
    }
  }

  void _openChapterPicker() {
    var selectMode = false;
    final selected = <String>{};

    showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: Motion.sheetStyle,
      backgroundColor: Colors.black,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Future<void> runBulk(
            Future<void> Function(Iterable<Book>) action,
            String doneMessage,
          ) async {
            final books = widget.seriesBooks.where(
              (b) => selected.contains(b.id),
            );
            Navigator.pop(sheetContext);
            await action(books);
            if (mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(doneMessage)));
            }
          }

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetContext).size.height * 0.75,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            selectMode
                                ? '${selected.length} selected'
                                : _main.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => setSheetState(() {
                            selectMode = !selectMode;
                            selected.clear();
                          }),
                          child: Text(
                            selectMode ? 'Cancel' : 'Select',
                            style: const TextStyle(color: Colors.white70),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _listedBooks.length,
                      itemBuilder: (context, i) {
                        final b = _listedBooks[i];
                        final current = b.id == _main.id;
                        final read = b.completed && !current;
                        final isSelected = selected.contains(b.id);
                        return ListTile(
                          selected: current || isSelected,
                          selectedTileColor: Colors.white.withValues(
                            alpha: 0.06,
                          ),
                          leading: selectMode
                              ? Checkbox(
                                  value: isSelected,
                                  onChanged: (_) => setSheetState(() {
                                    if (isSelected) {
                                      selected.remove(b.id);
                                    } else {
                                      selected.add(b.id);
                                    }
                                  }),
                                )
                              : current
                              ? const Icon(
                                  Icons.play_arrow,
                                  color: Colors.white,
                                )
                              : read
                              ? const Icon(
                                  Icons.check_circle,
                                  color: Colors.white38,
                                  size: 20,
                                )
                              : const Icon(
                                  Icons.circle_outlined,
                                  color: Colors.white24,
                                  size: 18,
                                ),
                          title: Text(
                            b.title,
                            style: TextStyle(
                              color: current
                                  ? Colors.white
                                  : read
                                  ? Colors.white38
                                  : Colors.white70,
                            ),
                          ),
                          subtitle: Text(
                            'Ch. ${formatChapterNumber(b.number)}',
                            style: const TextStyle(color: Colors.white38),
                          ),
                          onTap: () {
                            if (selectMode) {
                              setSheetState(() {
                                if (isSelected) {
                                  selected.remove(b.id);
                                } else {
                                  selected.add(b.id);
                                }
                              });
                              return;
                            }
                            Navigator.pop(sheetContext);
                            if (!current) _goToBook(b.id);
                          },
                        );
                      },
                    ),
                  ),
                  if (selectMode)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextButton.icon(
                              onPressed: selected.isEmpty
                                  ? null
                                  : () => runBulk(
                                      _markBooksRead,
                                      'Marked as read',
                                    ),
                              icon: const Icon(
                                Icons.check,
                                color: Colors.white70,
                                size: 18,
                              ),
                              label: const Text(
                                'Mark read',
                                style: TextStyle(color: Colors.white70),
                              ),
                            ),
                          ),
                          Expanded(
                            child: TextButton.icon(
                              onPressed: selected.isEmpty
                                  ? null
                                  : () => runBulk(
                                      _downloadBooks,
                                      'Queued for download',
                                    ),
                              icon: const Icon(
                                Icons.download_outlined,
                                color: Colors.white70,
                                size: 18,
                              ),
                              label: const Text(
                                'Download',
                                style: TextStyle(color: Colors.white70),
                              ),
                            ),
                          ),
                          Expanded(
                            child: TextButton.icon(
                              onPressed: selected.isEmpty
                                  ? null
                                  : () => runBulk(
                                      _deleteBooks,
                                      'Deleted downloads',
                                    ),
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.redAccent,
                                size: 18,
                              ),
                              label: const Text(
                                'Delete',
                                style: TextStyle(color: Colors.redAccent),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _onEndOfBook() {
    if (_showEndCard) return;
    _finished = true;
    _progressSync.sendNow(
      widget.backend,
      _main.id,
      page: _mainPage(widget.book.pageCount - 1),
      completed: true,
    );
    final next = _nextBook;
    if (next != null) {
      // Seamless chapter-to-chapter continuation - go straight into the
      // next chapter rather than stopping on an end card, since there's
      // somewhere real to go.
      _goToBook(next.id);
      return;
    }
    setState(() => _showEndCard = true);
  }

  void _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    final isRtl = _settings.direction == ReadingDirection.rtl;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      isRtl ? _stepBackward() : _stepForward();
    } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      isRtl ? _stepForward() : _stepBackward();
    } else if (event.logicalKey == LogicalKeyboardKey.escape) {
      // Peel back one layer at a time: panel, then chrome, then the reader.
      if (_panelOpen) {
        setState(() => _panelOpen = false);
      } else if (_overlayVisible) {
        _hideTimer?.cancel();
        _hoverShown = false;
        setState(() => _overlayVisible = false);
      } else {
        _close();
      }
    } else if (event.logicalKey == LogicalKeyboardKey.space ||
        event.logicalKey == LogicalKeyboardKey.pageDown) {
      final back =
          event.logicalKey == LogicalKeyboardKey.space &&
          HardwareKeyboard.instance.isShiftPressed;
      back ? _stepBackward() : _stepForward();
    } else if (event.logicalKey == LogicalKeyboardKey.pageUp) {
      _stepBackward();
    } else if (event.logicalKey == LogicalKeyboardKey.home) {
      _seek(0);
    } else if (event.logicalKey == LogicalKeyboardKey.end) {
      _seek(widget.book.pageCount - 1);
    } else if (event.logicalKey == LogicalKeyboardKey.bracketRight) {
      final next = _nextBook;
      if (next != null) _goToBook(next.id);
    } else if (event.logicalKey == LogicalKeyboardKey.bracketLeft) {
      final prev = _previousBook;
      if (prev != null) _goToBook(prev.id);
    } else if (event.logicalKey == LogicalKeyboardKey.keyC) {
      _togglePanel();
    } else if (event.logicalKey == LogicalKeyboardKey.keyM) {
      _cycleMode();
    } else if (event.logicalKey == LogicalKeyboardKey.keyD) {
      _toggleDirection();
    }
  }

  void _stepForward() {
    if (_currentPage >= widget.book.pageCount - 1) {
      _onEndOfBook();
      return;
    }
    _seek(_currentPage + 1);
  }

  void _stepBackward() {
    if (_currentPage <= 0) {
      final previous = _previousBook;
      // Land on the previous chapter's last page - going back should feel
      // like turning a page, not restarting or resuming somewhere else.
      if (previous != null) {
        _goToBook(previous.id, page: previous.pageCount - 1);
      }
      return;
    }
    _seek(_currentPage - 1);
  }

  Widget _buildPager() {
    switch (_settings.mode) {
      case ReaderMode.single:
        return SinglePageView(
          key: _singleKey,
          backend: widget.backend,
          pageCache: _pageCache,
          bookId: widget.book.id,
          pageCount: widget.book.pageCount,
          initialPage: _currentPage,
          settings: _settings,
          onPageChanged: _onPageChanged,
          onTapCenter: _toggleOverlay,
          onEndOfBook: _onEndOfBook,
        );
      case ReaderMode.double:
        return DoublePageView(
          key: _doubleKey,
          backend: widget.backend,
          pageCache: _pageCache,
          bookId: widget.book.id,
          pageCount: widget.book.pageCount,
          initialPage: _currentPage,
          settings: _settings,
          onPageChanged: _onPageChanged,
          onTapCenter: _toggleOverlay,
          onEndOfBook: _onEndOfBook,
        );
      case ReaderMode.verticalContinuous:
        return VerticalPageView(
          key: _verticalKey,
          backend: widget.backend,
          pageCache: _pageCache,
          bookId: widget.book.id,
          pageCount: widget.book.pageCount,
          initialPage: _currentPage,
          settings: _settings,
          onPageChanged: _onPageChanged,
          onTapCenter: _toggleOverlay,
          onEndOfBook: _onEndOfBook,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= _wideBreakpoint;
    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: Color(_settings.backgroundColor),
        // Listener + MouseRegion observe the mouse without joining the
        // gesture arena, so page taps, drags and zoom behave as before.
        body: Listener(
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.mouse &&
                e.buttons == kSecondaryMouseButton) {
              _openContextMenu(e.position);
            }
          },
          child: MouseRegion(
            onHover: _onHover,
            child: Stack(
              children: [
                Positioned.fill(
                  child: EdgeSwipe(
                    onPastStart: _stepBackward,
                    // Share captures this: the page as it's drawn, no menus.
                    child: RepaintBoundary(
                      key: _pagerBoundary,
                      child: ColoredBox(
                        color: Color(_settings.backgroundColor),
                        child: _buildPager(),
                      ),
                    ),
                  ),
                ),
                ReaderOverlay(
                  visible: _overlayVisible,
                  title: _main.title,
                  subtitle:
                      'Ch. ${formatChapterNumber(_main.number)}',
                  currentPage: _currentPage,
                  pageCount: widget.book.pageCount,
                  settings: _settings,
                  onSeek: _seek,
                  onClose: _close,
                  onOpenSettings: _openSettingsSheet,
                  onToggleDirection: _toggleDirection,
                  onCycleMode: _cycleMode,
                  onOpenChapters: wide ? _togglePanel : _openChapterPicker,
                  onShare: _openShareSheet,
                  onTogglePanelMode: _settings.mode == ReaderMode.single
                      ? _togglePanelMode
                      : null,
                ),
                if (_noteVisible && widget.fallbackNote != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      child: Center(
                        child: _FallbackBanner(
                          text: widget.fallbackNote!,
                          onDismiss: () => setState(() => _noteVisible = false),
                        ),
                      ),
                    ),
                  ),
                if (_settings.mode == ReaderMode.double &&
                    !_rotateDismissed &&
                    MediaQuery.orientationOf(context) == Orientation.portrait)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 24,
                    child: SafeArea(
                      child: Center(
                        child: _FallbackBanner(
                          icon: Icons.screen_rotation_rounded,
                          text:
                              'Turn your device sideways to see two pages at once.',
                          onDismiss: () =>
                              setState(() => _rotateDismissed = true),
                        ),
                      ),
                    ),
                  ),
                if (_panelModeActive &&
                    _panelRects != null &&
                    _panelPageBytes != null)
                  Positioned.fill(
                    child: PanelZoomView(
                      imageBytes: _panelPageBytes!,
                      panels: _panelRects!,
                      onExhausted: () =>
                          setState(() => _panelModeActive = false),
                      onExit: () => setState(() => _panelModeActive = false),
                      onPanelChanged: (i) => _panelIndex = i,
                    ),
                  ),
                Align(
                  alignment: const Alignment(0, -0.55),
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _hintShown ? 1 : 0,
                      duration: Motion.scaled(context, Motion.fast),
                      child: _hint.isEmpty ? null : _ToggleHint(text: _hint),
                    ),
                  ),
                ),
                if (_showEndCard)
                  _EndOfBookCard(
                    nextBook: _nextBook,
                    onNext: (id) {
                      setState(() => _showEndCard = false);
                      context.pushReplacement(
                        '/read/${Uri.encodeComponent(id)}',
                      );
                    },
                    onBackToSeries: () => context.go(
                      '/series/${Uri.encodeComponent(_main.seriesId)}',
                    ),
                    onDismiss: () => setState(() => _showEndCard = false),
                  ),
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: ChapterPanel.width,
                  child: IgnorePointer(
                    ignoring: !_panelOpen,
                    child: AnimatedSlide(
                      offset: _panelOpen ? Offset.zero : const Offset(1, 0),
                      duration: Motion.scaled(
                        context,
                        _panelOpen ? Motion.base : Motion.fast,
                      ),
                      curve: Motion.easeOut,
                      child: ChapterPanel(
                        title: _main.title,
                        books: _listedBooks,
                        currentId: _main.id,
                        onOpen: (b) => _goToBook(b.id),
                        onClose: _togglePanel,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EndOfBookCard extends StatelessWidget {
  final Book? nextBook;
  final ValueChanged<String> onNext;
  final VoidCallback onBackToSeries;
  final VoidCallback onDismiss;

  const _EndOfBookCard({
    required this.nextBook,
    required this.onNext,
    required this.onBackToSeries,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black54,
      alignment: Alignment.center,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Container(
            margin: const EdgeInsets.all(32),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.borderStrong),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle_rounded, size: 40, color: AppColors.accent),
                const SizedBox(height: 14),
                Text(
                  'Finished this book',
                  style: AppText.heading(size: 18),
                ),
                const SizedBox(height: 16),
                if (nextBook != null) ...[
                  Text(
                    'Next: ${nextBook!.title}',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body(size: 13.5, color: AppColors.text60),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(13),
                        ),
                      ),
                      onPressed: () => onNext(nextBook!.id),
                      child: Text('Continue to next',
                          style: AppText.body(size: 14.5, weight: FontWeight.w600, color: AppColors.page)),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: AppColors.borderStrong),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    onPressed: onBackToSeries,
                    child: Text('Back to series',
                        style: AppText.body(size: 14, color: AppColors.text)),
                  ),
                ),
                const SizedBox(height: 4),
                TextButton(
                  onPressed: onDismiss,
                  child: Text('Keep reading',
                      style: AppText.body(size: 13.5, color: AppColors.text45)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Says the chapter is coming from a backup source because the main one
/// failed. Amber, as for any "something is down, nothing is wrong with you"
/// notice (the design system "Warning"); tap to dismiss.
class _FallbackBanner extends StatelessWidget {
  final String text;
  final VoidCallback onDismiss;
  final IconData icon;
  const _FallbackBanner({
    required this.text,
    required this.onDismiss,
    this.icon = Icons.alt_route_rounded,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      button: true,
      label: '$text Tap to dismiss.',
      child: ExcludeSemantics(
        child: GestureDetector(
          onTap: onDismiss,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 560),
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.warningText, width: 2),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 18, color: AppColors.warningText),
              const SizedBox(width: 10),
              Flexible(
                child: Text(text, style: AppText.body(size: 13, color: AppColors.text)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ToggleHint extends StatelessWidget {
  final String text;
  const _ToggleHint({required this.text});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Text(text, style: AppText.body(size: 14, color: Colors.white)),
      ),
    );
  }
}
