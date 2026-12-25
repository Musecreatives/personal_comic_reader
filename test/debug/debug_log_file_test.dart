import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/debug/debug_log.dart';

void main() {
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
