import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../app/brand_seal.dart';
import '../../app/design_tokens.dart';
import '../../app/providers.dart';
import '../../core/backend/reader_backend.dart';
import '../../core/sync/sync_client.dart';

/// Sign in (or create an account) to shaddai-sync, the app's own small
/// cross-device sync service - separate from any Komga/Kavita/Suwayomi
/// server login. This is the very first screen the app can show: without
/// a session, nothing else (onboarding, home, a server's library) is
/// reachable, since History/Collections/Appearance/Stats all key off
/// whichever account is signed in.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _inviteCodeController = TextEditingController();
  late final _urlController =
      TextEditingController(text: ref.read(syncClientProvider).baseUrl);

  bool _creatingAccount = false;
  bool _editingUrl = false;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _inviteCodeController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = 'Enter a username and password.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final client = ref.read(syncClientProvider);
    final container = ProviderScope.containerOf(context);
    client.baseUrl = SyncClient.normalizeUrl(_urlController.text) ??
        SyncClient.defaultBaseUrl();
    try {
      final result = _creatingAccount
          ? await client.register(
              username: username,
              password: password,
              inviteCode: _inviteCodeController.text.trim(),
            )
          : await client.login(username: username, password: password);

      client.updateToken(result.token);
      final auth = ref.read(authStoreProvider);
      await auth.saveSession(token: result.token, username: result.username);
      await auth.saveSyncUrl(client.baseUrl);
      ref.read(currentUsernameProvider.notifier).state = result.username;
      // On a new account, and on any sign-in with no servers yet (a second
      // device before sync has carried them over): otherwise a friend lands
      // on "No server configured" asking for a Komga login they never set.
      if (_creatingAccount || ref.read(serverStoreProvider).listServers().isEmpty) {
        await _addPresetKomga(client, password);
      }
      await _addSharedManga(client, result.username, password);

      unawaited(startSync(container));

      if (mounted) context.go('/home');
    } catch (e) {
      setState(() => _error = _describeError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// A friend reaches the owner's Suwayomi through the gateway with their
  /// own sign-in, and keeps their own manga library there. Added on every
  /// sign-in it's missing from, so friends who joined before it existed get
  /// it too. Best effort, like [_addPresetKomga]; Komga stays the active one.
  Future<void> _addSharedManga(SyncClient client, String username, String password) async {
    try {
      final me = await client.me();
      final url = me.suwayomiUrl;
      if (me.isOwner || url == null) return;
      final store = ref.read(serverStoreProvider);
      final key = url.toLowerCase();
      if (store.listServers().any((s) =>
          s.type == ServerType.suwayomi && s.baseUrl.toLowerCase() == key)) {
        return;
      }
      await store.saveServer(
        ServerConfig(
          id: const Uuid().v4(),
          name: 'Shaddai Manga',
          type: ServerType.suwayomi,
          baseUrl: url,
          username: username,
        ),
        password: password,
      );
      ref.read(serverListRevisionProvider.notifier).state++;
    } catch (_) {}
  }

  /// The service makes a friend's Komga login with their account; add it
  /// so they never type it. Best effort: without it, Home still offers
  /// "Add Shaddai Komga", and sync carries the server to their other devices.
  Future<void> _addPresetKomga(SyncClient client, String password) async {
    try {
      final komga = (await client.me()).komga;
      if (komga == null) return;
      final store = ref.read(serverStoreProvider);
      final id = const Uuid().v4();
      await store.saveServer(
        ServerConfig(
          id: id,
          name: 'Shaddai Komga',
          type: ServerType.komga,
          baseUrl: komga.url,
          username: komga.username,
        ),
        password: password,
      );
      await store.setActiveServerId(id);
      ref.read(activeServerIdProvider.notifier).state = id;
      ref.read(serverListRevisionProvider.notifier).state++;
    } catch (_) {}
  }

  String _describeError(Object e) {
    final message = e.toString();
    if (message.contains('403')) return 'Invalid invite code.';
    if (message.contains('409')) return 'That username is already taken.';
    if (message.contains('401')) return 'Wrong username or password.';
    if (message.contains('400')) {
      return 'Username required, password must be 8+ characters.';
    }
    final host = Uri.tryParse(ref.read(syncClientProvider).baseUrl)?.host;
    return "Couldn't reach the sync server at $host - check the address "
        'below and your connection.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.page,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: const BrandSeal(size: 72),
                  ),
                  const SizedBox(height: 20),
                  Text('Shaddai Reader',
                      textAlign: TextAlign.center,
                      style: AppText.largeTitle(size: 28)),
                  const SizedBox(height: 8),
                  Text(
                    _creatingAccount
                        ? 'Create your account to sync history and settings across devices.'
                        : 'Sign in to sync your history and settings across devices.',
                    textAlign: TextAlign.center,
                    style: AppText.body(size: 14, color: AppColors.text60),
                  ),
                  const SizedBox(height: 28),
                  _Field(
                    controller: _usernameController,
                    label: 'Username',
                    action: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                  _Field(
                    controller: _passwordController,
                    label: 'Password',
                    obscure: true,
                    // The invite code is still to come on a new account.
                    action: _creatingAccount
                        ? TextInputAction.next
                        : TextInputAction.done,
                    onSubmitted: _creatingAccount ? null : _submit,
                  ),
                  if (_creatingAccount) ...[
                    const SizedBox(height: 12),
                    _Field(
                      controller: _inviteCodeController,
                      label: 'Invite code',
                      onSubmitted: _submit,
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(_error!, style: AppText.body(size: 13, color: AppColors.dangerText)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _submitting ? null : _submit,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                    ),
                    child: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_creatingAccount ? 'Create account' : 'Sign in',
                            style: AppText.body(size: 15, weight: FontWeight.w600, color: AppColors.page)),
                  ),
                  const SizedBox(height: 14),
                  TextButton(
                    onPressed: _submitting
                        ? null
                        : () => setState(() {
                              _creatingAccount = !_creatingAccount;
                              _error = null;
                            }),
                    child: Text(
                      _creatingAccount
                          ? 'Already have an account? Sign in'
                          : "Don't have an account? Create one",
                      style: AppText.body(size: 13, color: AppColors.accentLink),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_editingUrl)
                    _Field(
                      controller: _urlController,
                      label: 'Sync server',
                      onSubmitted: _submit,
                    )
                  else
                    TextButton(
                      onPressed: _submitting
                          ? null
                          : () => setState(() => _editingUrl = true),
                      child: Text(
                        'Sync server: ${Uri.tryParse(_urlController.text)?.host ?? _urlController.text} · Change',
                        style: AppText.mono(size: 11, color: AppColors.text45),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool obscure;
  final TextInputAction action;
  final VoidCallback? onSubmitted;
  const _Field({
    required this.controller,
    required this.label,
    this.obscure = false,
    this.action = TextInputAction.done,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      textInputAction: action,
      onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
      style: AppText.body(size: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: AppText.body(size: 13, color: AppColors.text45),
        filled: true,
        fillColor: AppColors.fillSubtle,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.border),
        ),
      ),
    );
  }
}
