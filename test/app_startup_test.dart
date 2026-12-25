// Slow is not broken: past 45 seconds the logo stays with a line saying so,
// and only a real failure shows the error screen.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/app/brand_seal.dart';
import 'package:shaddai_reader/main.dart';

void main() {
  final slowLine = find.textContaining('Still opening your library');
  final failed = find.text('Shaddai Reader could not start');

  // iPhone, iPhone SE, and the tablet sizes CLAUDE.md asks for.
  for (final size in const [Size(390, 844), Size(320, 568), Size(1101, 688), Size(688, 1101)]) {
    testWidgets('a slow start says so, then the app opens at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      LaunchSplash.reset();
      LaunchSplash.firstFrame = Future.value();
      Widget shown = const SizedBox();
      final opened = Completer<void>();
      unawaited(startUp(() async {
        await opened.future;
        shown = const MaterialApp(home: Text('app'));
      }, show: (w) => shown = w));

      await tester.pumpWidget(shown);
      await tester.pump(const Duration(seconds: 44));
      await tester.pumpWidget(shown);
      expect(slowLine, findsNothing);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(shown);
      await tester.pump(const Duration(seconds: 3));
      expect(slowLine, findsOneWidget);
      expect(failed, findsNothing);
      expect(tester.getRect(slowLine).overlaps(tester.getRect(find.text('Shaddai Reader'))),
          isFalse);

      opened.complete();
      await tester.pump();
      await tester.pumpWidget(shown);
      expect(find.text('app'), findsOneWidget);
    });
  }

  testWidgets('a real failure still shows the error, and never the slow line',
      (tester) async {
    Widget shown = const SizedBox();
    await startUp(() async => throw StateError('broken'), show: (w) => shown = w);
    await tester.pumpWidget(shown);
    expect(failed, findsOneWidget);
    expect(find.textContaining('broken'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpWidget(shown);
    expect(failed, findsOneWidget);
  });

  testWidgets('a locked iPhone is waited for; other platforms go straight on',
      (tester) async {
    var unlocked = false, done = false;
    unawaited(untilUnlocked(() async => unlocked).then((_) => done = true));
    await tester.pump(const Duration(minutes: 5));
    expect(done, isFalse);
    unlocked = true;
    await tester.pump(const Duration(seconds: 1));
    expect(done, isTrue);
    await untilUnlocked(() async => null);
  });
}
