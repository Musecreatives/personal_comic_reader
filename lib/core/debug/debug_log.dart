import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum LogLevel { info, warning, error }

class LogEntry {
  final DateTime at;
  final LogLevel level;
  final String message;
  final String? stack;
  LogEntry(this.level, this.message, {this.stack, DateTime? at})
      : at = at ?? DateTime.now();

  factory LogEntry.fromJson(Map<String, dynamic> j) => LogEntry(
      LogLevel.values.byName(j['level'] as String), j['message'] as String,
      stack: j['stack'] as String?, at: DateTime.parse(j['at'] as String).toLocal());

  Map<String, dynamic> toJson() => {
        'at': at.toUtc().toIso8601String(),
        'level': level.name,
        'message': message,
        'stack': ?stack,
      };
}

/// One HTTP call, filled in as it completes.
class NetworkEntry {
  final DateTime at = DateTime.now();
  final String method;
  final Uri uri;
  final String? requestBody;
  int? status;
  Duration? duration;
  String? error;
  int? bytes;
  String? responseBody;

  NetworkEntry(this.method, this.uri, this.requestBody);

  bool get pending => status == null && error == null;
  bool get failed => error != null || (status ?? 0) >= 400;

  Map<String, dynamic> toJson() => {
        'at': at.toUtc().toIso8601String(),
        'method': method,
        'url': '$uri',
        'status': ?status,
        'ms': ?duration?.inMilliseconds,
        'error': ?error,
        'bytes': ?bytes,
        'request': ?requestBody,
        'response': ?responseBody,
      };
}

/// In-app logs and network activity (the Pulse idea): kept in memory, shown
/// on the Diagnostics screen and attached to problem reports. Warnings,
/// errors and failed calls also go to a file ([persistTo]), so they outlive
/// the crash they explain.
class DebugLog extends ChangeNotifier {
  DebugLog._();
  static final instance = DebugLog._();

  @visibleForTesting
  factory DebugLog.forTest() => DebugLog._();

  static const _max = 400;
  static const _previewChars = 2000;
  static const _debugModeKey = 'debug_mode';

  final logs = ListQueue<LogEntry>();
  final network = ListQueue<NetworkEntry>();

  /// Debug mode shows a floating button over every screen.
  final debugMode = ValueNotifier(false);

  bool _notifyQueued = false;

  /// Hooks Flutter/platform errors and debugPrint, and restores debug mode.
  Future<void> install() async {
    final flutterError = FlutterError.onError;
    FlutterError.onError = (d) {
      log(d.exceptionAsString(), level: LogLevel.error, stack: d.stack);
      flutterError?.call(d);
    };
    final platformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, s) {
      log('$e', level: LogLevel.error, stack: s);
      return platformError?.call(e, s) ?? false;
    };
    final print = debugPrint;
    debugPrint = (m, {wrapWidth}) {
      if (m != null) log(m);
      print(m, wrapWidth: wrapWidth);
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      debugMode.value = prefs.getBool(_debugModeKey) ?? false;
    } catch (_) {}
  }

  Future<void> setDebugMode(bool on) async {
    debugMode.value = on;
    try {
      await (await SharedPreferences.getInstance()).setBool(_debugModeKey, on);
    } catch (_) {}
  }

  static const _maxSaved = 200;
  File? _file;
  File? _running;
  int _saved = 0;
  String _route = '';

  /// Whether the previous run ended while the app was on screen, without
  /// the system telling it: a native crash, or killed for using too much
  /// memory. Neither leaves an error in Dart to catch.
  bool endedBadly = false;

  /// Loads what the previous run left in [dirPath] and saves this run's
  /// problems there as they happen. [watchForCrashes] is for phones, where
  /// leaving the screen always comes before a normal end. [onScreen] is
  /// false when iOS starts the app in the background for the chapter check.
  Future<void> persistTo(String dirPath,
      {required bool watchForCrashes, bool onScreen = true}) async {
    try {
      final file = File('$dirPath${Platform.pathSeparator}problems.jsonl');
      if (await file.exists()) {
        final old = <LogEntry>[];
        for (final line in const LineSplitter()
            .convert(utf8.decode(await file.readAsBytes(), allowMalformed: true))) {
          try {
            old.add(LogEntry.fromJson(jsonDecode(line) as Map<String, dynamic>));
          } catch (_) {} // Cut off by the crash.
        }
        final keep = old.length > _maxSaved ? old.sublist(old.length - _maxSaved) : old;
        await file.writeAsString([for (final e in keep) '${jsonEncode(e.toJson())}\n'].join());
        for (final e in keep.reversed) {
          logs.addFirst(e);
        }
      }
      _file = file;
      if (!watchForCrashes) return;
      final running = File('$dirPath${Platform.pathSeparator}on_screen');
      if (await running.exists()) {
        endedBadly = true;
        log(
            'The app closed by itself last time (a crash, or the system took '
            'its memory back). Last screen: ${await running.readAsString()}',
            level: LogLevel.error);
      }
      _running = running;
      setOnScreen(onScreen);
    } catch (_) {
      // Logging must never stop the app from starting.
    }
  }

  /// Marks the app as on screen, or as gone from it (a normal end).
  void setOnScreen(bool on) {
    final running = _running;
    if (running == null) return;
    try {
      if (on) {
        running.writeAsStringSync(_route);
      } else if (running.existsSync()) {
        running.deleteSync();
      }
    } catch (_) {}
  }

  /// The current screen, named in the note about a crash.
  set route(String path) {
    _route = path;
    if (_running?.existsSync() ?? false) setOnScreen(true);
  }

  /// Written at once, not buffered: the next line of code may be the crash.
  void _save(LogEntry e) {
    // An error repeating every frame must not fill the disk.
    if (_file == null || _saved >= _maxSaved) return;
    _saved++;
    try {
      _file!.writeAsStringSync('${jsonEncode(e.toJson())}\n', mode: FileMode.append);
    } catch (_) {}
  }

  void log(String message, {LogLevel level = LogLevel.info, Object? stack}) {
    final entry = LogEntry(level, message, stack: stack?.toString());
    logs.addLast(entry);
    if (level != LogLevel.info) _save(entry);
    while (logs.length > _max) {
      logs.removeFirst();
    }
    _changed();
  }

  int get errorCount =>
      logs.where((e) => e.level == LogLevel.error).length +
      network.where((e) => e.failed).length;

  void clear() {
    logs.clear();
    try {
      _file?.writeAsStringSync('');
    } catch (_) {}
    network.clear();
    _changed();
  }

  // Entries can be added mid-build (a debugPrint inside build); notifying
  // listeners right then would setState during build.
  void _changed() {
    if (_notifyQueued) return;
    _notifyQueued = true;
    Timer.run(() {
      _notifyQueued = false;
      notifyListeners();
    });
  }

  static String? _preview(Object? data) {
    if (data == null) return null;
    String text;
    if (data is String) {
      text = data;
    } else if (data is Map || data is List<Object?> && data is! List<int>) {
      try {
        text = jsonEncode(data);
      } catch (_) {
        return null;
      }
    } else {
      return null; // bytes, streams, form data
    }
    return text.length > _previewChars ? '${text.substring(0, _previewChars)}…' : text;
  }

  /// Bodies with passwords, invite codes or the ntfy topic in them. Reports
  /// carry the log, so these are never written to it.
  static bool _private(RequestOptions o) => const [
        '/auth/', '/records/connections', '/notify', '/admin/invites',
      ].any(o.path.contains);

  late final interceptor = InterceptorsWrapper(
    onRequest: (options, handler) {
      // Added before any auth interceptor, so the URL has no api_key yet.
      final e = NetworkEntry(options.method, options.uri,
          _private(options) ? null : _preview(options.data));
      options.extra['debugEntry'] = e;
      network.addLast(e);
      while (network.length > _max) {
        network.removeFirst();
      }
      _changed();
      handler.next(options);
    },
    onResponse: (res, handler) {
      final e = res.requestOptions.extra['debugEntry'];
      if (e is NetworkEntry) {
        e.status = res.statusCode;
        e.duration = DateTime.now().difference(e.at);
        final data = res.data;
        if (data is List<int>) e.bytes = data.length;
        if (!_private(res.requestOptions)) {
          e.responseBody = _preview(data);
        }
        _changed();
      }
      handler.next(res);
    },
    onError: (err, handler) {
      final e = err.requestOptions.extra['debugEntry'];
      if (e is NetworkEntry) {
        e.status = err.response?.statusCode;
        e.duration = DateTime.now().difference(e.at);
        e.error = err.message ?? err.type.name;
        if (!_private(err.requestOptions)) {
          e.responseBody = _preview(err.response?.data);
        }
        _save(LogEntry(LogLevel.warning,
            '${e.method} ${e.uri.replace(query: '')} failed: ${e.status ?? err.type.name}'));
        _changed();
      }
      handler.next(err);
    },
  );
}

/// A Dio whose calls show up on the Diagnostics screen.
Dio trackedDio(BaseOptions options) =>
    Dio(options)..interceptors.add(DebugLog.instance.interceptor);
