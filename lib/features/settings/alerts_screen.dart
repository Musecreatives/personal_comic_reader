import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/design_tokens.dart';
import '../../app/providers.dart';
import '../../core/sync/sync_client.dart';
import '../shared/back_button.dart';
import '../shared/error_state.dart';

/// Alerts the server sends through the ntfy app, so they arrive even when a
/// phone never wakes this one. Off until the reader turns them on.
class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key});

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  AlertSettings? _alerts;
  Object? _error;
  bool _quiet = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final alerts = await ref.read(syncClientProvider).alerts();
      final quiet = !kIsWeb && await ref.read(chapterWatchStoreProvider).loadQuiet();
      if (mounted) {
        setState(() {
          _alerts = alerts;
          _quiet = quiet;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      _say(AppErrorState.errorHeadline(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _turn(bool on) => _run(() async {
        final alerts = await ref.read(syncClientProvider).setAlerts(on);
        if (mounted) setState(() => _alerts = alerts);
        if (!on && _quiet) await _setQuiet(false);
      });

  Future<void> _setQuiet(bool quiet) async {
    await ref.read(chapterWatchStoreProvider).saveQuiet(quiet);
    if (mounted) setState(() => _quiet = quiet);
  }

  @override
  Widget build(BuildContext context) {
    final alerts = _alerts;
    return Scaffold(
      backgroundColor: AppColors.page,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppScreenHeader(title: 'Phone alerts', titleSize: 28),
            Expanded(
              child: alerts != null
                  ? _body(alerts)
                  : Center(
                      child: _error == null
                          ? const CircularProgressIndicator()
                          : TextButton(
                              onPressed: () {
                                setState(() => _error = null);
                                _load();
                              },
                              child: const Text("Couldn't load alerts. Try again"),
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(AlertSettings alerts) {
    final topic = alerts.topic;
    final server = Uri.parse(alerts.server).host;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 112),
          children: [
            _Toggle(
              title: 'Send alerts through ntfy',
              help: 'New chapters in what you read on this library, and series '
                  'requests. They arrive in the free ntfy app.',
              value: alerts.enabled,
              onChanged: _busy ? null : _turn,
            ),
            Text(
              'The titles in your alerts pass through $server, a service outside '
              'your library. Anyone who has your topic can read them, so keep it '
              'to yourself. Turning alerts off and on gives you a new one.',
              style: AppText.body(size: 13, color: AppColors.text60),
            ),
            if (alerts.enabled && topic != null) ...[
              const SizedBox(height: 24),
              Text('YOUR TOPIC', style: AppText.sectionLabel()),
              const SizedBox(height: 8),
              SelectableText(topic, style: AppText.mono(size: 13)),
              const SizedBox(height: 8),
              Text(
                'Install ntfy, allow its notifications, tap + and paste the topic.',
                style: AppText.body(size: 13, color: AppColors.text60),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: topic));
                      _say('Topic copied');
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy topic'),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await ref.read(syncClientProvider).testAlert();
                              _say('Test sent. Look for it in ntfy');
                            }),
                    child: const Text('Send a test'),
                  ),
                ],
              ),
              // The web app never sends alerts of its own.
              if (!kIsWeb) ...[
                const SizedBox(height: 20),
                _Toggle(
                  title: "Mute this app's own alerts here",
                  help: 'So this device does not tell you twice. Series on other '
                      'servers you added will not alert either.',
                  value: _quiet,
                  onChanged: _busy ? null : _setQuiet,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  final String title;
  final String help;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const _Toggle({
    required this.title,
    required this.help,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: AppText.body(size: 15, weight: FontWeight.w500)),
        subtitle: Text(help, style: AppText.body(size: 13, color: AppColors.text60)),
        value: value,
        onChanged: onChanged,
        activeThumbColor: Colors.white,
        activeTrackColor: AppColors.accent,
      );
}
