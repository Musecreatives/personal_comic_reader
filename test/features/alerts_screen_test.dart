import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/app/providers.dart';
import 'package:shaddai_reader/core/notifications/chapter_check.dart';
import 'package:shaddai_reader/core/notifications/chapter_watch_store.dart';
import 'package:shaddai_reader/core/sync/sync_client.dart';
import 'package:shaddai_reader/features/settings/alerts_screen.dart';

class _Client extends Fake implements SyncClient {
  bool on = false, down = false;
  int tests = 0;
  @override
  Future<AlertSettings> alerts() async {
    if (down) throw DioException.connectionError(requestOptions: RequestOptions(), reason: '');
    return AlertSettings(
        enabled: on, topic: on ? 'shaddai-${'a' * 32}' : null, server: 'https://ntfy.sh');
  }

  @override
  Future<AlertSettings> setAlerts(bool enabled) {
    on = enabled;
    return alerts();
  }

  @override
  Future<void> testAlert() async => tests++;
}

class _Watch extends Fake implements ChapterWatchStore {
  bool quiet = false;
  @override
  Future<bool> loadQuiet() async => quiet;
  @override
  Future<void> saveQuiet(bool value) async => quiet = value;
}

void main() {
  for (final size in const [Size(375, 667), Size(1101, 688), Size(688, 1101)]) {
    testWidgets('alerts turn on, test, mute and turn off at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = _Client()..down = true;
      final watch = _Watch();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          syncClientProvider.overrideWithValue(client),
          chapterWatchStoreProvider.overrideWithValue(watch),
        ],
        child: const MaterialApp(home: AlertsScreen()),
      ));
      await tester.pumpAndSettle();
      client.down = false;
      await tester.tap(find.textContaining('Try again'));
      await tester.pumpAndSettle();

      expect(find.text('YOUR TOPIC'), findsNothing);
      expect(find.textContaining('pass through ntfy.sh'), findsOneWidget);
      await tester.tap(find.text('Send alerts through ntfy'));
      await tester.pumpAndSettle();
      expect(find.text('shaddai-${'a' * 32}'), findsOneWidget);

      await tester.ensureVisible(find.text('Send a test'));
      await tester.tap(find.text('Send a test'));
      await tester.pump();
      expect(client.tests, 1);
      await tester.pumpAndSettle(const Duration(seconds: 5));

      final mute = find.text("Mute this app's own alerts here");
      await tester.scrollUntilVisible(mute, 100, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(mute);
      await tester.pumpAndSettle();
      expect(watch.quiet, isTrue);

      final main = find.text('Send alerts through ntfy');
      await tester.scrollUntilVisible(main, -100, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(main);
      await tester.pumpAndSettle();
      await tester.tap(main);
      await tester.pumpAndSettle();
      expect(client.on, isFalse);
      expect(watch.quiet, isFalse, reason: 'nothing else would tell them');
    });
  }

  test('the app is only quiet while ntfy is really on', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ChapterWatchStore(dir.path);
    final client = _Client()..on = true;
    expect(await leftToNtfy(client, store), isFalse);
    await store.saveQuiet(true);
    expect(await leftToNtfy(client, store), isTrue);
    expect(await leftToNtfy(null, store), isFalse, reason: 'signed out');
    client.down = true;
    expect(await leftToNtfy(client, store), isFalse, reason: 'server unreachable');
    expect(await store.loadQuiet(), isTrue);
    client
      ..down = false
      ..on = false;
    expect(await leftToNtfy(client, store), isFalse, reason: 'off elsewhere');
    expect(await store.loadQuiet(), isFalse);
  });
}
