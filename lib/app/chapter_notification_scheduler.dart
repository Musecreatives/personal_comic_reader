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
import '../core/network/home_ca.dart';
import '../core/notifications/chapter_check.dart';
import '../core/notifications/chapter_watch_store.dart';
import '../core/storage/server_store.dart';
import 'providers.dart';

bool get _isDesktop =>
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// Also the iOS BGTaskScheduler identifier (Info.plist, AppDelegate.swift).
const _backgroundTask = 'com.shaddaicommunications.reader.chapterCheck';

final _mobileNotifications = FlutterLocalNotificationsPlugin();

/// Checks every server's "continue reading" series for new chapters and
/// notifies for each: every 20 minutes while the app is open, and on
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

  @override
  void initState() {
    super.initState();
    if (!_isDesktop && !_isMobile) return;
    _first = Timer(const Duration(seconds: 30), _check);
    _timer = Timer.periodic(const Duration(minutes: 20), (_) => _check());
  }

  @override
  void dispose() {
    _first?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    final store = ref.read(chapterWatchStoreProvider);
    try {
      // Keep the background check's copy of the server list current.
      await store.saveServers([
        for (final s in ref.read(serverListProvider))
          if (s.type != ServerType.local) s,
      ]);
      await _runCheck(await ref.read(allBackendsProvider.future), store);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Future<void> _runCheck(List<ReaderBackend> backends, ChapterWatchStore store) async {
  final counts = await store.loadCounts();
  final found = await findNewChapters(backends, counts);
  await store.saveCounts(counts);
  for (final n in found) {
    await _show(n);
  }
}

Future<void> _show(NewChapters n) async {
  const title = 'New chapter';
  final body = '${n.seriesTitle} - now ${n.count} chapters';
  if (_isDesktop) {
    await LocalNotification(title: title, body: body).show();
    return;
  }
  await _mobileNotifications.show(
    // One notification per series: a later one replaces it.
    id: n.key.hashCode & 0x7fffffff,
    title: title,
    body: body,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails('new_chapters', 'New chapters',
          channelDescription: 'A series you are reading has a new chapter'),
      iOS: DarwinNotificationDetails(),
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
      // Only its secure-storage half is used (getPassword), so no init().
      final passwords = ServerStore();
      final unused = LocalLibraryStore(); // Local servers aren't in the copy.
      final backends = [
        for (final s in await store.loadServers())
          buildBackend(s, await passwords.getPassword(s.id) ?? '',
              localStore: unused),
      ];
      await _runCheck(backends, store);
    } catch (_) {}
    return true;
  });
}
