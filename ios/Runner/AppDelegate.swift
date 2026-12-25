import Flutter
import UIKit
import UserNotifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Background time for downloads (download_keep_alive.dart).
  private var downloadTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Without a delegate iOS drops every notification that arrives while the
    // app is open, which is when most checks run.
    UNUserNotificationCenter.current().delegate = self
    // The new-chapter check (chapter_notification_scheduler.dart) runs in
    // its own engine, which needs the plugins too. Same identifier as
    // Info.plist's BGTaskSchedulerPermittedIdentifiers.
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "com.shaddaicommunications.reader.chapterCheck",
      earliestBeginInSeconds: 3600)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackgroundTime")
    else { return }
    FlutterMethodChannel(name: "shaddai/background_time", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return result(nil) }
        if call.method == "begin" {
          if self.downloadTask == .invalid {
            self.downloadTask = UIApplication.shared.beginBackgroundTask(withName: "downloads") {
              [weak self] in self?.endDownloadTask()
            }
          }
        } else {
          self.endDownloadTask()
        }
        result(nil)
      }
  }

  private func endDownloadTask() {
    guard downloadTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(downloadTask)
    downloadTask = .invalid
  }
}
