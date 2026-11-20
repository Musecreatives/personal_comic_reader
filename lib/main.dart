import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'app/brand_seal.dart';
import 'app/chapter_notification_scheduler.dart';
import 'app/connectivity_banner.dart';
import 'app/download_keep_alive.dart';
import 'app/design_tokens.dart';
import 'app/providers.dart';
import 'app/router.dart';
import 'app/sync_scheduler.dart';
import 'app/theme.dart';
import 'backends/local/local_library_store.dart';
import 'backends/suwayomi/suwayomi_backend.dart';
import 'core/appearance/appearance_settings.dart';
import 'core/appearance/appearance_store.dart';
import 'core/collections/collections_store.dart';
import 'core/debug/debug_log.dart';
import 'core/downloads/download_manager.dart';
import 'core/history/history_store.dart';
import 'core/history/stopped_series_store.dart';
import 'core/downloads/download_store.dart';
import 'core/offline/offline_snapshot.dart';
import 'core/kapowarr/kapowarr_config_store.dart';
import 'core/local_watch/watch_folder_service.dart';
import 'core/local_watch/watch_folder_store.dart';
import 'core/comicvine/comicvine_key_store.dart';
import 'core/media_pool/media_pool_config_store.dart';
import 'core/notifications/chapter_watch_store.dart';
import 'core/reader/page_cache.dart';
import 'core/reader/progress_sync.dart';
import 'core/reader/reader_settings_store.dart';
import 'core/sources/hidden_sources_store.dart';
import 'core/sources/skipped_backups_store.dart';
import 'core/stats/reading_stats_store.dart';
import 'core/storage/last_route_store.dart';
import 'core/storage/server_store.dart';
import 'core/network/home_ca.dart';
import 'core/sync/auth_store.dart';
import 'core/sync/connections_sync.dart';
import 'core/sync/sync_client.dart';
import 'core/sync/sync_queue.dart';
import 'features/local_library/local_library_screen.dart' show localLibraryRevisionProvider;
import 'features/debug/report_sheet.dart';

/// Starts the app. If anything before the first frame throws or hangs, the
/// screen would otherwise stay on the launch screen forever with no clue
/// why, so show what went wrong instead.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await _start().timeout(const Duration(seconds: 45));
  } catch (e, st) {
    DebugLog.instance.log('Startup failed: $e', level: LogLevel.error, stack: st);
    runApp(StartupErrorApp(error: e, stack: st));
  }
}

/// What the screen shows when [main] could not start the app.
class StartupErrorApp extends StatelessWidget {
  final Object error;
  final StackTrace stack;
  const StartupErrorApp({super.key, required this.error, required this.stack});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      home: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                'Shaddai Reader could not start',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const Text('Take a screenshot of this and send it over.'),
              const SizedBox(height: 16),
              SelectableText('$error\n\n$stack',
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _start() async {
  if (!kIsWeb) {
    // Before any HTTP client exists: trust the home server's Caddy root
    // (see home_ca.dart) on top of the system's roots.
    SecurityContext.defaultContext
        .setTrustedCertificatesBytes(utf8.encode(homeCaPem));
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    // Draw behind the status and navigation bars, as Android 15 apps do;
    // the navigation bar and pages pad themselves by the system insets.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ));
  }
  await DebugLog.instance.install();
  Directory? supportDir;
  if (kIsWeb) {
    // path_provider has no web implementation; Hive uses IndexedDB on web
    // regardless of the path passed in, so the default is fine there.
    await Hive.initFlutter();
  } else {
    // Use the OS app-data directory (not the user's visible Documents
    // folder, which on Windows is usually OneDrive-synced) so box files
    // don't clutter it or get cloud-synced as loose, meaningless filenames.
    supportDir = await getApplicationSupportDirectory();
    Hive.init(supportDir.path);
  }

  final serverStore = ServerStore();
  await serverStore.init();

  final readerSettingsStore = ReaderSettingsStore();
  await readerSettingsStore.init();

  final progressSync = ProgressSync();
  await progressSync.init();

  final skippedBackupsStore = SkippedBackupsStore();
  await skippedBackupsStore.init();

  final downloadStore = DownloadStore();
  await downloadStore.init();
  final downloadManager = DownloadManager(
    store: downloadStore,
    // A Suwayomi chapter whose source fails comes from a linked backup.
    findFallback: (backend, bookId) async {
      if (backend is! SuwayomiBackend) return null;
      final copy = await backend.fallbackFor(await backend.getBook(bookId),
          skip: skippedBackupsStore.isSkipped);
      return copy == null ? null : (bookId: copy.book.id, pageCount: copy.book.pageCount);
    },
  );

  final pageCache = PageCache(downloadStore: downloadStore);
  await pageCache.init();

  final offlineSnapshot = OfflineSnapshot();
  await offlineSnapshot.init();

  final kapowarrConfigStore = KapowarrConfigStore();
  await kapowarrConfigStore.init();

  final mediaPoolConfigStore = MediaPoolConfigStore();
  await mediaPoolConfigStore.init();

  // Every connection above follows the signed-in account (startSync).
  final comicVineKeyStore = ComicVineKeyStore();
  final connectionsSync = ConnectionsSync(
    servers: serverStore,
    kapowarr: kapowarrConfigStore,
    comicVine: comicVineKeyStore,
    mediaPool: mediaPoolConfigStore,
  );
  await connectionsSync.init();

  final readingStatsStore = ReadingStatsStore();
  await readingStatsStore.init();

  final appearanceStore = AppearanceStore();
  await appearanceStore.init();
  final initialAppearance = appearanceStore.get();
  AppColors.configure(initialAppearance);

  final historyStore = HistoryStore();
  await historyStore.init();

  final collectionsStore = CollectionsStore();
  await collectionsStore.init();

  final stoppedSeriesStore = StoppedSeriesStore();
  await stoppedSeriesStore.init();

  final hiddenSourcesStore = HiddenSourcesStore();
  await hiddenSourcesStore.init();

  final localLibraryStore = LocalLibraryStore(
    pagesDir: supportDir == null
        ? null
        : Directory('${supportDir.path}${Platform.pathSeparator}local_library_pages'),
  );
  await localLibraryStore.init();

  final watchFolderStore = WatchFolderStore();
  await watchFolderStore.init();

  final chapterWatchStore = ChapterWatchStore(supportDir?.path ?? '');
  await setUpChapterNotifications();

  final authStore = AuthStore();
  final syncToken = await authStore.getToken();
  final syncUsername = await authStore.getUsername();

  final syncQueue = SyncQueue();
  await syncQueue.init();

  final syncClient =
      SyncClient(
          baseUrl: await authStore.getSyncUrl() ?? SyncClient.defaultBaseUrl(),
          token: syncToken);

  final lastRouteStore =
      LastRouteStore(activeServerId: serverStore.getActiveServerId);
  var lastRoute = await lastRouteStore.getLastRoute();
  // A saved route from a previous signed-in session (or /login itself)
  // shouldn't override the auth gate below in either direction.
  if (lastRoute == '/login' || lastRoute == '/') lastRoute = null;
  final defaultLocation =
      serverStore.listServers().isEmpty ? '/onboarding' : '/home';
  // Reopen on the last screen - but a screen deeper than a tab is opened on
  // top of its tab rather than on its own. Alone in the stack it had
  // nothing to go back to: back buttons did nothing and iOS swipe-back had
  // nowhere to swipe to.
  final restore = syncToken == null ? null : lastRoute;
  final tab = restore == null ? null : _tabFor(restore);
  final initialLocation = syncToken == null
      ? '/login'
      : (tab ?? restore ?? defaultLocation);
  final router = buildRouter(
    initialLocation: initialLocation,
    onRouteChange: lastRouteStore.setLastRoute,
  );
  if (tab != null && restore != tab) {
    WidgetsBinding.instance.addPostFrameCallback((_) => router.push(restore!));
  }

  // `container` isn't assigned until below, but this closure is only ever
  // called later (on a filesystem event), by which point it will be - a
  // plain forward reference, not a use-before-assignment.
  late final ProviderContainer container;
  final watchFolderService = WatchFolderService(
    libraryStore: localLibraryStore,
    watchStore: watchFolderStore,
    onImported: () =>
        container.read(localLibraryRevisionProvider.notifier).state++,
  );

  container = ProviderContainer(
      overrides: [
        serverStoreProvider.overrideWithValue(serverStore),
        readerSettingsStoreProvider.overrideWithValue(readerSettingsStore),
        progressSyncProvider.overrideWithValue(progressSync),
        pageCacheProvider.overrideWithValue(pageCache),
        kapowarrConfigStoreProvider.overrideWithValue(kapowarrConfigStore),
        mediaPoolConfigStoreProvider.overrideWithValue(mediaPoolConfigStore),
        comicVineKeyStoreProvider.overrideWithValue(comicVineKeyStore),
        connectionsSyncProvider.overrideWithValue(connectionsSync),
        downloadStoreProvider.overrideWithValue(downloadStore),
        offlineSnapshotProvider.overrideWithValue(offlineSnapshot),
        downloadManagerProvider.overrideWithValue(downloadManager),
        readingStatsStoreProvider.overrideWithValue(readingStatsStore),
        appearanceStoreProvider.overrideWithValue(appearanceStore),
        appearanceProvider.overrideWith((ref) => initialAppearance),
        historyStoreProvider.overrideWithValue(historyStore),
        collectionsStoreProvider.overrideWithValue(collectionsStore),
        stoppedSeriesStoreProvider.overrideWithValue(stoppedSeriesStore),
        hiddenSourcesStoreProvider.overrideWithValue(hiddenSourcesStore),
        skippedBackupsStoreProvider.overrideWithValue(skippedBackupsStore),
        localLibraryStoreProvider.overrideWithValue(localLibraryStore),
        watchFolderStoreProvider.overrideWithValue(watchFolderStore),
        watchFolderServiceProvider.overrideWithValue(watchFolderService),
        chapterWatchStoreProvider.overrideWithValue(chapterWatchStore),
        authStoreProvider.overrideWithValue(authStore),
        syncQueueProvider.overrideWithValue(syncQueue),
        syncClientProvider.overrideWithValue(syncClient),
        currentUsernameProvider.overrideWith((ref) => syncUsername),
      ],
  );

  // Best-effort - don't block startup on a network round trip. Failures
  // just mean this device stays on what it already has locally until
  // the next successful sync (e.g. next app launch).
  if (syncToken != null) unawaited(startSync(container));
  keepDownloadsAlive(downloadManager);
  unawaited(resumeDownloads(container));
  unawaited(watchFolderService.start());

  runApp(UncontrolledProviderScope(
    container: container,
    child: ShaddaiReaderApp(router: router),
  ));
}

const _tabs = ['/home', '/search', '/library', '/history', '/settings'];

/// The tab a saved route lives under (the tab itself for a tab root), or
/// null for routes outside the tabs (login, onboarding).
String? _tabFor(String route) {
  final path = Uri.parse(route).path;
  if (_tabs.contains(path)) return path;
  if (path.startsWith('/onboarding') || path == '/login') return null;
  if (path.startsWith('/settings') ||
      path.startsWith('/collections') ||
      path == '/local-library' ||
      path == '/debug' ||
      path == '/stats') {
    return '/settings';
  }
  if (path.startsWith('/library/')) return '/library';
  return '/home';
}

/// Flutter only drag-scrolls with touch and trackpads by default, so on
/// desktop a mouse couldn't move horizontal shelves at all (a vertical wheel
/// doesn't scroll them). Let a mouse click-and-drag too.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices =>
      {...super.dragDevices, PointerDeviceKind.mouse};
}

class ShaddaiReaderApp extends ConsumerStatefulWidget {
  final GoRouter router;
  const ShaddaiReaderApp({super.key, required this.router});

  @override
  ConsumerState<ShaddaiReaderApp> createState() => _ShaddaiReaderAppState();
}

class _ShaddaiReaderAppState extends ConsumerState<ShaddaiReaderApp>
    with WidgetsBindingObserver {
  GoRouter get router => widget.router;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The System theme mode follows the device: repaint when it flips
  // between light and dark.
  @override
  void didChangePlatformBrightness() {
    if (ref.read(appearanceProvider).themeMode == AppThemeMode.system) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final appearance = ref.watch(appearanceProvider);
    // AppColors is a set of mutable statics (every screen reads them
    // directly rather than via Theme.of(context) for the design-package
    // surfaces) - resync them here, then key the subtree on the settings so
    // Flutter tears down and rebuilds every descendant from scratch instead
    // of diffing against widgets built with the old colors.
    AppColors.configure(appearance);
    return MaterialApp.router(
      key: ValueKey((appearance, AppColors.resolvedMode(appearance))),
      title: 'Shaddai Reader',
      scrollBehavior: const _AppScrollBehavior(),
      theme: buildAppTheme(appearance),
      routerConfig: router,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => LaunchSplash(
        child: SyncScheduler(
          child: ChapterNotificationScheduler(
            child: ConnectivityBanner(
              child: _DebugButton(
                router: router,
                child: RepaintBoundary(
                  key: screenBoundaryKey,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// In debug mode, a bug button over every screen that opens Diagnostics,
/// with a count of errors and failed calls so far.
class _DebugButton extends StatelessWidget {
  final GoRouter router;
  final Widget child;
  const _DebugButton({required this.router, required this.child});

  @override
  Widget build(BuildContext context) {
    final log = DebugLog.instance;
    return ValueListenableBuilder(
      valueListenable: log.debugMode,
      builder: (context, on, _) => !on
          ? child
          : Stack(
              children: [
                child,
                Positioned(
                  right: 14,
                  bottom: 110 + MediaQuery.paddingOf(context).bottom,
                  child: ListenableBuilder(
                    listenable: log,
                    builder: (context, _) => Badge(
                      isLabelVisible: log.errorCount > 0,
                      label: Text('${log.errorCount}'),
                      // Tap: report what's on screen. Hold: Diagnostics.
                      child: GestureDetector(
                        onLongPress: () => router.push('/debug'),
                        child: FloatingActionButton.small(
                          heroTag: 'debug',
                          tooltip: 'Report a problem (hold for Diagnostics)',
                          backgroundColor: AppColors.card,
                          foregroundColor: AppColors.text,
                          onPressed: () {
                            final nav = router
                                .routerDelegate.navigatorKey.currentContext;
                            if (nav != null) showReportSheet(nav);
                          },
                          child: const Icon(Icons.bug_report_outlined),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
