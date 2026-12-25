// Logins must be readable while an iPhone is locked, and moving the ones
// older versions saved must not lose any.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/sync/auth_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('logins are saved so a locked iPhone can still read them', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final values = <String, String>{'sync_auth_token': 't', 'sync_auth_username': 'u'};
    final savedAs = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final key = args['key'] as String?;
      if (call.method == 'read') return values[key];
      if (call.method == 'write') {
        values[key!] = args['value']! as String;
        savedAs[key] = (args['options']! as Map)['accessibility'] as String;
      }
      return null;
    });

    await AuthStore().resave();

    expect(values, {'sync_auth_token': 't', 'sync_auth_username': 'u'});
    expect(savedAs, {
      'sync_auth_token': 'first_unlock',
      'sync_auth_username': 'first_unlock',
    });
  });
}
