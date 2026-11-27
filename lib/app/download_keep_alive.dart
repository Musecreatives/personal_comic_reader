import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../core/downloads/download_manager.dart';
import '../core/downloads/download_models.dart';
import '../core/downloads/ios_page_handoff.dart';

/// AppDelegate.swift: asks iOS for background time while downloads run.
const _iosChannel = MethodChannel('shaddai/background_time');

/// Keeps downloads going when the app leaves the screen. On Android a
/// foreground service, with a "3 chapters left" notification, holds the
/// process while a chapter is downloading. On iOS the app asks for the
/// extra time iOS gives an app that's finishing something (about 30
/// seconds); whatever is left carries on when the app is reopened
/// (DownloadManager.resumePending).
void keepDownloadsAlive(DownloadManager manager) {
  if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
  if (Platform.isAndroid) {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'downloads',
        channelName: 'Downloads',
        channelDescription: 'Shown while chapters download',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        // Swiping the app away ends its downloads, so end the service too.
        stopWithTask: true,
        // Screen off: keep the CPU and the Wi-Fi radio awake.
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  if (Platform.isIOS) {
    // Leaving the screen: iOS's own downloader takes the rest of the queue
    // (ios_page_handoff.dart), inside the background time asked for below.
    AppLifecycleListener(onPause: () {
      if (manager.isBusy) handOffPages(manager).catchError((_) {});
    });
  }

  var active = false;
  String? shown;
  Future<void> update() async {
    final busy = manager.isBusy;
    if (Platform.isIOS) {
      if (busy != active) {
        active = busy;
        await _iosChannel.invokeMethod(busy ? 'begin' : 'end');
      }
      return;
    }
    if (!busy) {
      if (active) await FlutterForegroundTask.stopService();
      active = false;
      shown = null;
      return;
    }
    final left = manager.store
        .listTasks()
        .where((t) => t.state == DownloadState.queued || t.state == DownloadState.running)
        .length;
    final text = left == 1 ? '1 chapter left' : '$left chapters left';
    if (!active) {
      active = true;
      await FlutterForegroundTask.startService(
        serviceId: 4242,
        notificationTitle: 'Downloading chapters',
        notificationText: text,
      );
    } else if (text != shown) {
      await FlutterForegroundTask.updateService(notificationText: text);
    }
    shown = text;
  }

  // One update at a time, in order: page progress fires often.
  var chain = Future<void>.value();
  manager.changes.listen((_) {
    chain = chain.then((_) => update()).catchError((_) {});
  });
}
