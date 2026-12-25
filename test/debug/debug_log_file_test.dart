import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:shaddai_reader/core/debug/debug_log.dart';
import 'package:shaddai_reader/core/debug/problem_reports.dart';

void main() {
  test('a report never carries passwords, invite codes or the alert topic', () async {
    final log = DebugLog.forTest();
    final dio = Dio(BaseOptions(baseUrl: 'http://t'))..interceptors.add(log.interceptor);
    final server = DioAdapter(dio: dio);
    const secret = {'x': 'hunter2'};
    for (final path in ['/auth/login', '/records/connections', '/notify', '/admin/invites']) {
      server.onPut(path, (s) => s.reply(200, secret), data: secret);
      await dio.put(path, data: secret);
      server.onPost(path, (s) => s.reply(500, secret), data: secret);
      await expectLater(dio.post(path, data: secret), throwsA(isA<DioException>()));
    }
    server.onPut('/records/history', (s) => s.reply(200, {'x': 'kept'}), data: Matchers.any);
    await dio.put('/records/history', data: {});

    final report = jsonEncode(
        buildReport(kind: ReportKind.crash, title: 't', details: '', log: log));
    expect(report, isNot(contains('hunter2')));
    expect(report, contains('/records/connections'), reason: 'the call itself still shows');
    expect(report, contains('kept'));
  });

  test('errors outlive a crash, and only a crash is reported as one', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('debug_log');
    addTearDown(() => dir.delete(recursive: true));

    final first = DebugLog.forTest();
    await first.persistTo(dir.path, watchForCrashes: true);
    expect(first.endedBadly, isFalse);
    first
      ..route = '/read/9'
      ..log('chatter')
      ..log('page 3 broke', level: LogLevel.error);
    // Killed here, still on screen, with half a line written.
    File('${dir.path}/problems.jsonl').writeAsStringSync('{"at":"20', mode: FileMode.append);

    final second = DebugLog.forTest();
    await second.persistTo(dir.path, watchForCrashes: true);
    expect(second.endedBadly, isTrue);
    expect(second.logs.first.message, 'page 3 broke');
    expect(second.logs.last.message, contains('/read/9'));
    expect(second.logs.map((e) => e.message), isNot(contains('chatter')));
    second.setOnScreen(false); // Left normally.

    final third = DebugLog.forTest();
    await third.persistTo(dir.path, watchForCrashes: true);
    expect(third.endedBadly, isFalse);
  });
}
