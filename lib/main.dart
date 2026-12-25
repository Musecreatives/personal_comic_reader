import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
import 'core/debug/problem_reports.dart';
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

Future<void> main() {
  WidgetsFlutterBinding.ensureInitialized();
  return startUp(_start, show: runApp);
}

/// Shows the logo while [start] opens the app. If [start] throws, the screen
/// would otherwise stay on the logo with no clue why, so show what went
/// wrong. Being slow is not a failure (a big library, or a phone that paused
/// the app halfway): then only a line under the logo says so.
@visibleForTesting
Future<void> startUp(Future<void> Function() start,
    {required void Function(Widget) show}) async {
  // On screen from the first frame; the stores open behind it.
  show(const LoadingApp());
  final slow = Timer(const Duration(seconds: 45), () {
    DebugLog.instance.log('Startup is taking over 45 seconds', level: LogLevel.warning);
    show(const LoadingApp(slow: true));
  });
  try {
    await start();
  } catch (e, st) {
    DebugLog.instance.log('Startup failed: $e', level: LogLevel.error, stack: st);
    show(StartupErrorApp(error: e, stack: st));
  } finally {
    slow.cancel();
  }
}

/// iOS can start the app in the background (the new-chapter check) while the
/// phone is locked, when the saved logins can't be read and trying fails the
/// whole startup. Wait for the unlock; elsewhere [available] gives null.
@visibleForTesting
Future<void> untilUnlocked(Future<bool?> Function() available) async {
  while (await available() == false) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// The logo animation alone, until [_start] puts the app under it.
class LoadingApp extends StatelessWidget {
  final bool slow;
  const LoadingApp({super.key, this.slow = false});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        home: LaunchSplash(
          hold: true,
          note: slow
              ? 'Still opening your library…\nIf this stays for minutes, close the app and open it again.'
              : null,
          child: ColoredBox(color: AppColors.page, child: const SizedBox.expand()),
        ),
      );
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
    Hive.init(null);
  } else {
    // Use the OS app-data directory (not the user's visible Documents
    // folder, which on Windows is usually OneDrive-synced) so box files
    // don't clutter it or get cloud-synced as loose, meaningless filenames.
    supportDir = await getApplicationSupportDirectory();
    await DebugLog.instance.persistTo(supportDir.path,
        watchForCrashes: Platform.isAndroid || Platform.isIOS,
        onScreen: switch (WidgetsBinding.instance.lifecycleState) {
          null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
          _ => false,
        });
    Hive.init(supportDir.path);
  }
  await untilUnlocked(
      const FlutterSecureStorage().isCupertinoProtectedDataAvailable);

  final serverStore = ServerStore();

  final readerSettingsStore = ReaderSettingsStore();

  final progressSync = ProgressSync();

  final skippedBackupsStore = SkippedBackupsStore();

  final downloadStore = DownloadStore();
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

  final offlineSnapshot = OfflineSnapshot(downloads: downloadStore);

  final kapowarrConfigStore = KapowarrConfigStore();

  final mediaPoolConfigStore = MediaPoolConfigStore();

  // Every connection above follows the signed-in account (startSync).
  final comicVineKeyStore = ComicVineKeyStore();
  final connectionsSync = ConnectionsSync(
    servers: serverStore,
    kapowarr: kapowarrConfigStore,
    comicVine: comicVineKeyStore,
    mediaPool: mediaPoolConfigStore,
  );

  final readingStatsStore = ReadingStatsStore();

  final appearanceStore = AppearanceStore();
  final historyStore = HistoryStore();

  final collectionsStore = CollectionsStore();

  final stoppedSeriesStore = StoppedSeriesStore();

  final hiddenSourcesStore = HiddenSourcesStore();

  final localLibraryStore = LocalLibraryStore(
    pagesDir: supportDir == null
        ? null
        : Directory('${supportDir.path}${Platform.pathSeparator}local_library_pages'),
  );

  final watchFolderStore = WatchFolderStore();

  final chapterWatchStore = ChapterWatchStore(supportDir?.path ?? '');
  unawaited(setUpChapterNotifications());

  final authStore = AuthStore();
  final syncQueue = SyncQueue();

  // Each opens its own file, so all at once.
  await Future.wait([
    serverStore.init(),
    readerSettingsStore.init(),
    progressSync.init(),
    skippedBackupsStore.init(),
    downloadStore.init(),
    pageCache.init(),
    offlineSnapshot.init(),
    kapowarrConfigStore.init(),
    mediaPoolConfigStore.init(),
    connectionsSync.init(),
    readingStatsStore.init(),
    appearanceStore.init(),
    historyStore.init(),
    collectionsStore.init(),
    stoppedSeriesStore.init(),
    hiddenSourcesStore.init(),
    localLibraryStore.init(),
    watchFolderStore.init(),
    syncQueue.init(),
  ]);
  final (syncToken, syncUsername, syncUrl) = await (
    authStore.getToken(),
    authStore.getUsername(),
    authStore.getSyncUrl(),
  ).wait;
  final initialAppearance = appearanceStore.get();
  AppColors.configure(initialAppearance);

  final syncClient =
      SyncClient(
          baseUrl: syncUrl ?? SyncClient.defaultBaseUrl(),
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
    onRouteChange: (path) {
      DebugLog.instance.route = path;
      lastRouteStore.setLastRoute(path);
    },
  );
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
  if (syncToken != null) {
    unawaited(startSync(container).then((_) => _reportLastCrash(container)));
  }
  if (!kIsWeb && Platform.isIOS) {
    unawaited(_moveLogins(authStore, serverStore));
  }
  keepDownloadsAlive(downloadManager);
  unawaited(resumeDownloads(container));
  unawaited(watchFolderService.start());

  runApp(UncontrolledProviderScope(
    container: container,
    child: ShaddaiReaderApp(router: router),
  ));
  if (tab != null && restore != tab) {
    // runApp swaps the app in on a timer; the loading screen may draw a
    // frame before that, so wait for the app's own first one.
    Timer.run(() => WidgetsBinding.instance
        .addPostFrameCallback((_) => router.push(restore!)));
  }
}

/// Once per device: logins saved by older versions, for the background check
/// to read while the phone is locked (see backgroundSecrets).
Future<void> _moveLogins(AuthStore auth, ServerStore servers) async {
  const done = 'logins_moved';
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(done) ?? false) return;
    await auth.resave();
    await servers.resavePasswords();
    await prefs.setBool(done, true);
  } catch (e) {
    // Locked halfway, say; the next launch carries on.
    DebugLog.instance.log('Moving saved logins failed: $e', level: LogLevel.warning);
  }
}

/// After a run that ended in a crash, files a report with its saved log on
/// the owner's own sync server. Only for the owner: a friend's log holds
/// what they read, so theirs is sent only when they press Report.
Future<void> _reportLastCrash(ProviderContainer c) async {
  if (!DebugLog.instance.endedBadly ||
      c.read(syncStatusProvider).phase != SyncPhase.idle ||
      !c.read(isOwnerProvider)) {
    return;
  }
  try {
    await sendReport(
        c.read(syncClientProvider),
        buildReport(
            kind: ReportKind.crash,
            title: 'The app closed by itself',
            details: 'Sent automatically on the next launch.'));
  } catch (e) {
    DebugLog.instance.log('Crash report not sent: $e', level: LogLevel.warning);
  }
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      DebugLog.instance.setOnScreen(state == AppLifecycleState.resumed);

  // Flutter drops its decoded images itself; the reader's pages are ours.
  @override
  void didHaveMemoryPressure() {
    DebugLog.instance.log('The system is short of memory', level: LogLevel.warning);
    ref.read(pageCacheProvider).releaseMemory();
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
              onOpenDownloads: () => router.push('/settings/downloads'),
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
