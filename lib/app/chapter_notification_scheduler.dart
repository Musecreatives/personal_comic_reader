import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../backends/local/local_library_store.dart';
import '../core/backend/reader_backend.dart';
import '../core/debug/debug_log.dart';
import '../core/network/home_ca.dart';
import '../core/notifications/chapter_check.dart';
import '../core/notifications/chapter_watch_store.dart';
import '../core/notifications/request_check.dart';
import '../core/storage/server_store.dart';
import '../core/sync/auth_store.dart';
import '../core/sync/sync_client.dart';
import 'providers.dart';

bool get _isDesktop =>
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// Also the iOS BGTaskScheduler identifier (Info.plist, AppDelegate.swift).
const _backgroundTask = 'com.shaddaicommunications.reader.chapterCheck';

final _mobileNotifications = FlutterLocalNotificationsPlugin();

/// Checks for series requests (new ones for the owner, answers for a friend)
/// and every server's "continue reading" series for new chapters, and
/// notifies: shortly after the app opens or comes back, every 20 minutes while the app is open, and on
/// Android/iOS also in the background through workmanager (Android about
/// hourly; iOS whenever it decides to give the app a background refresh).
class ChapterNotificationScheduler extends ConsumerStatefulWidget {
  final Widget child;
  const ChapterNotificationScheduler({super.key, required this.child});

  @override
  ConsumerState<ChapterNotificationScheduler> createState() =>
      _ChapterNotificationSchedulerState();
}

class _ChapterNotificationSchedulerState
    extends ConsumerState<ChapterNotificationScheduler> {
  Timer? _first;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  DateTime? _last;

  @override
  void initState() {
    super.initState();
    if (!_isDesktop && !_isMobile) return;
    _first = Timer(const Duration(seconds: 5), _check);
    _timer = Timer.periodic(const Duration(minutes: 20), (_) => _check());
    // Timers stop while a phone has the app in the background.
    _lifecycle = AppLifecycleListener(onResume: () {
      final last = _last;
      if (last != null &&
          DateTime.now().difference(last) > const Duration(minutes: 5)) {
        _check();
      }
    });
  }

  @override
  void dispose() {
    _first?.cancel();
    _timer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    _last = DateTime.now();
    final store = ref.read(chapterWatchStoreProvider);
    final signedIn = ref.read(currentUsernameProvider) != null;
    final client = ref.read(syncClientProvider);
    final quiet = await leftToNtfy(signedIn ? client : null, store);
    if (signedIn) {
      try {
        final waiting = await _checkRequests(client, store, quiet: quiet);
        if (mounted) ref.read(waitingRequestsProvider.notifier).state = waiting;
      } catch (e) {
        DebugLog.instance.log('Request check failed: $e', level: LogLevel.warning);
      }
    }
    if (!mounted) return;
    try {
      // Keep the background check's copy of the server list current.
      await store.saveServers([
        for (final s in ref.read(serverListProvider))
          if (s.type != ServerType.local) s,
      ]);
      final backends = await ref.read(allBackendsProvider.future);
      await _runCheck(backends, store, quiet: quiet);
      if (!mounted) return;
      final pending = await store.loadPending();
      if (pending.isEmpty || !mounted) return;
      if (ref.read(downloadStoreProvider).autoDownload) {
        await downloadNewChapters(
            backends, pending, ref.read(downloadManagerProvider));
      } else {
        pending.clear(); // Turning it on later starts from then.
      }
      await store.savePending(pending);
    } catch (e) {
      DebugLog.instance.log('New-chapter check failed: $e', level: LogLevel.warning);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Notifies about series requests; returns how many wait for the owner.
Future<int> _checkRequests(SyncClient client, ChapterWatchStore store,
    {required bool quiet}) async {
  final me = await client.me();
  final requests = await client.requests(all: me.isOwner);
  final seen = await store.loadRequests();
  final notice = requestNotice(requests, seen, username: me.username, owner: me.isOwner);
  if (notice != null && !quiet) {
    await _notify(_requestsId, notice.title, notice.body, _requestsChannel);
  }
  // After showing: a failed notification is tried again next time.
  await store.saveRequests(seen);
  return me.isOwner ? requests.where((r) => r.status == 'waiting').length : 0;
}

Future<void> _runCheck(List<ReaderBackend> backends, ChapterWatchStore store,
    {required bool quiet}) async {
  final counts = await store.loadCounts();
  final found = await findNewChapters(backends, counts);
  await store.saveCounts(counts);
  if (found.isNotEmpty) {
    final pending = await store.loadPending();
    for (final n in found) {
      pending[n.key] = (pending[n.key] ?? 0) + n.added;
    }
    await store.savePending(pending);
  }
  if (quiet) return;
  for (final n in found) {
    // One notification per series: a later one replaces it.
    await _notify(n.key.hashCode & 0x7fffffff, 'New chapter',
        '${n.seriesTitle} - now ${n.count} chapters', _chaptersChannel);
  }
}

const _chaptersChannel = AndroidNotificationDetails('new_chapters', 'New chapters',
    channelDescription: 'A series you are reading has a new chapter');
const _requestsChannel = AndroidNotificationDetails('requests', 'Requests',
    channelDescription: 'Series friends ask for, and answers to yours');
const _requestsId = 4243;

Future<void> _notify(
    int id, String title, String body, AndroidNotificationDetails channel) async {
  if (_isDesktop) {
    await LocalNotification(title: title, body: body).show();
    return;
  }
  await _mobileNotifications.show(
    id: id,
    title: title,
    body: body,
    notificationDetails: NotificationDetails(
      android: channel,
      iOS: const DarwinNotificationDetails(),
    ),
  );
}

Future<void> _initMobileNotifications() => _mobileNotifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );

/// Called once from main() before runApp(). Asks for notification
/// permission without waiting for the answer, so startup never blocks on
/// the dialog.
Future<void> setUpChapterNotifications() async {
  try {
    if (_isDesktop) {
      await localNotifier.setup(appName: 'Shaddai Reader');
      return;
    }
    if (!_isMobile) return;
    await _initMobileNotifications();
    unawaited(_mobileNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission());
    unawaited(_mobileNotifications
        .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, sound: true));
    await Workmanager().initialize(chapterCheckDispatcher);
    await Workmanager().registerPeriodicTask(
      _backgroundTask,
      _backgroundTask,
      frequency: const Duration(hours: 1),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (_) {
    // Notifications are a nice-to-have; never fail startup over them.
  }
}

/// The background check, in its own isolate: no Riverpod and no Hive (the
/// app's isolate may have the same boxes open), so the server list comes
/// from [ChapterWatchStore]'s copy and passwords from secure storage.
@pragma('vm:entry-point')
void chapterCheckDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      SecurityContext.defaultContext
          .setTrustedCertificatesBytes(utf8.encode(homeCaPem));
    } catch (_) {}
    try {
      await _initMobileNotifications();
      final store = ChapterWatchStore((await getApplicationSupportDirectory()).path);
      var quiet = false;
      try {
        final auth = AuthStore();
        final token = await auth.getToken();
        if (token != null) {
          final client = SyncClient(
              baseUrl: await auth.getSyncUrl() ?? SyncClient.defaultBaseUrl(),
              token: token);
          quiet = await leftToNtfy(client, store);
          await _checkRequests(client, store, quiet: quiet);
        }
      } catch (_) {
        // The sync service is down; chapters may still be reachable.
      }
      // Only its secure-storage half is used (getPassword), so no init().
      final passwords = ServerStore();
      final unused = LocalLibraryStore(); // Local servers aren't in the copy.
      final backends = [
        for (final s in await store.loadServers())
          buildBackend(s, await passwords.getPassword(s.id) ?? '',
              localStore: unused),
      ];
      await _runCheck(backends, store, quiet: quiet);
    } catch (_) {}
    return true;
  });
}
