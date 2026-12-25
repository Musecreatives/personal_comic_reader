import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/app/providers.dart';
import 'package:shaddai_reader/core/sync/sync_client.dart';
import 'package:shaddai_reader/features/auth/login_screen.dart';

void main() {
  testWidgets('shows the sync server and lets it be changed', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          syncClientProvider.overrideWithValue(
              SyncClient(baseUrl: SyncClient.publicUrl)),
        ],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );

    expect(find.text('Sync server: reader.shaddaicommunications.com · Change'),
        findsOneWidget);

    await tester.tap(find.textContaining('Sync server:'));
    await tester.pump();

    expect(find.widgetWithText(TextField, 'Sync server'), findsOneWidget);
    expect(find.text(SyncClient.publicUrl), findsOneWidget);
  });

  testWidgets('Enter in the last field submits, in both modes', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          syncClientProvider.overrideWithValue(
              SyncClient(baseUrl: SyncClient.publicUrl)),
        ],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    // Left empty, so a submit shows this instead of calling the server.
    final submitted = find.text('Enter a username and password.');

    await tester.showKeyboard(find.widgetWithText(TextField, 'Password'));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, findsOneWidget);

    await tester.tap(find.textContaining('Create one'));
    await tester.pump();
    expect(submitted, findsNothing);
    // Creating an account, the invite code comes after the password.
    await tester.showKeyboard(find.widgetWithText(TextField, 'Password'));
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(submitted, findsNothing);
    await tester.showKeyboard(find.widgetWithText(TextField, 'Invite code'));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, findsOneWidget);
  });
}
