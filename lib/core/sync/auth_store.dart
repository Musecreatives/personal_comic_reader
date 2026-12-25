import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secure storage for the logins the background chapter check needs. iOS
/// runs it mostly while the phone is locked, when the default storage can't
/// be read; this kind can, once the phone was unlocked after a restart.
/// Values saved the old way are still found, and [AuthStore.resave] /
/// ServerStore.resavePasswords move them over.
const backgroundSecrets = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock));

/// Persists the signed-in shaddai-sync session (bearer token + username)
/// in secure storage, mirroring [ServerStore]'s pattern for the same
/// package - web-safe (IndexedDB + WebCrypto), no shared_preferences
/// fallback needed.
class AuthStore {
  static const _tokenKey = 'sync_auth_token';
  static const _usernameKey = 'sync_auth_username';
  // Kept on sign-out: the next sign-in on this device goes to the same place.
  static const _urlKey = 'sync_url';

  final FlutterSecureStorage _secure;

  AuthStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ?? backgroundSecrets;

  Future<String?> getToken() => _secure.read(key: _tokenKey);

  Future<String?> getUsername() => _secure.read(key: _usernameKey);

  /// The sync server chosen on the sign-in screen; null means the default.
  Future<String?> getSyncUrl() => _secure.read(key: _urlKey);

  Future<void> saveSyncUrl(String url) => _secure.write(key: _urlKey, value: url);

  Future<void> saveSession({required String token, required String username}) async {
    await _secure.write(key: _tokenKey, value: token);
    await _secure.write(key: _usernameKey, value: username);
  }

  /// Saving again is what moves a value to [backgroundSecrets].
  Future<void> resave() async {
    for (final key in const [_tokenKey, _usernameKey, _urlKey]) {
      final value = await _secure.read(key: key);
      if (value != null) await _secure.write(key: key, value: value);
    }
  }

  Future<void> clear() async {
    await _secure.delete(key: _tokenKey);
    await _secure.delete(key: _usernameKey);
  }
}
