import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'design_tokens.dart';
import 'providers.dart';

/// Wraps the app with a slim "you're offline" banner and flushes the
/// queued progress updates as soon as connectivity comes back - web
/// reports connectivity via `navigator.onLine` through the same package,
/// so this works there too, not just native.
class ConnectivityBanner extends ConsumerStatefulWidget {
  final Widget child;
  final VoidCallback? onOpenDownloads;
  const ConnectivityBanner({super.key, required this.child, this.onOpenDownloads});

  @override
  ConsumerState<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends ConsumerState<ConnectivityBanner> {
  bool _offline = false;

  /// The network works but the active server doesn't answer.
  bool _serverDown = false;

  Timer? _recheck;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<List<ConnectivityResult>>? _changes;

  @override
  void initState() {
    super.initState();
    Connectivity().checkConnectivity().then(_handle);
    _changes = Connectivity().onConnectivityChanged.listen(_handle);
    _lifecycle = AppLifecycleListener(onResume: _look);
  }

  void _look() => Connectivity().checkConnectivity().then(_handle);

  @override
  void dispose() {
    _recheck?.cancel();
    _changes?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _handle(List<ConnectivityResult> results) async {
    final serverId = ref.read(activeServerIdProvider);
    // iOS says "none" before it has checked the network, and while a VPN
    // like Tailscale (re)connects, though the internet works. Believe it
    // only when the server doesn't answer either.
    var answers = await _serverAnswers();
    final nowOffline = isFullyOffline(results) && answers != true;
    // One slow answer isn't an outage: ask twice before saying so.
    if (!nowOffline && answers == false && mounted) answers = await _serverAnswers();
    if (!mounted) return;
    // Switched servers while asking: that answer is about the old one.
    if (serverId != ref.read(activeServerIdProvider)) return;
    final serverDown = !nowOffline && answers == false;
    // No change event comes when a wrong "none" clears or a server starts or
    // stops, so look again.
    _recheck?.cancel();
    _recheck = Timer(
        nowOffline || serverDown ? const Duration(seconds: 15) : const Duration(minutes: 2),
        _look);
    if (serverDown && serverId != null) {
      ref.read(offlineSnapshotProvider)
          .markDown(serverId, wait: const Duration(seconds: 30));
    }
    final wasOffline = _offline || _serverDown;
    // Saved series/chapter lists are served at once instead of timing out.
    ref.read(offlineSnapshotProvider).offline = nowOffline;
    ref.read(isOfflineProvider.notifier).state = nowOffline;
    if (_offline != nowOffline || _serverDown != serverDown) {
      setState(() {
        _offline = nowOffline;
        _serverDown = serverDown;
      });
    }

    if (wasOffline && !nowOffline && !serverDown) {
      final backend = ref.read(activeBackendProvider).valueOrNull;
      if (backend != null) {
        ref.read(progressSyncProvider).flushQueue(backend);
      }
    }
  }

  /// Whether the active server answers: any HTTP answer will do, even 401,
  /// except a proxy saying nobody is behind it. Null when there is no
  /// server to ask (imported comics).
  Future<bool?> _serverAnswers() async {
    final url = ref.read(activeServerConfigProvider)?.baseUrl ?? '';
    if (!url.startsWith('http')) return null;
    const wait = Duration(seconds: 4);
    try {
      final res = await Dio(BaseOptions(
        connectTimeout: wait,
        receiveTimeout: wait,
        validateStatus: (_) => true,
      )).head<void>(url);
      return !isServerDown(res.statusCode);
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeServerIdProvider, (_, _) => _look());
    if (!_offline && !_serverDown) return widget.child;
    final media = MediaQuery.of(context);
    return Column(
      children: [
        _OfflineBar(
          topInset: media.padding.top,
          label: _offline ? 'OFFLINE' : 'SERVER NOT ANSWERING',
          onTap: widget.onOpenDownloads,
        ),
        // The bar sits under the status bar, so the screen below must not
        // pad for it again.
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

/// Amber, not red: being offline is a state, not an error (DESIGN.md).
class _OfflineBar extends StatelessWidget {
  final double topInset;
  final String label;
  final VoidCallback? onTap;
  const _OfflineBar({required this.topInset, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.card,
      child: InkWell(
        onTap: onTap,
        child: Container(
        width: double.infinity,
        constraints: BoxConstraints(minHeight: topInset + 44),
        padding: EdgeInsets.fromLTRB(16, topInset + 6, 16, 7),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.border)),
        ),
        child: Semantics(
          liveRegion: true,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                size: 14,
                color: AppColors.warningText,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '$label · OPEN DOWNLOADS',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.mono(size: 10.5, color: AppColors.warningText),
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

/// A gateway's "nobody home": 502-504, and Cloudflare's 52x and 530.
@visibleForTesting
bool isServerDown(int? status) =>
    status != null && (status == 530 || status >= 502 && status <= 526);

@visibleForTesting
bool isFullyOffline(List<ConnectivityResult> results) =>
    results.every((r) => r == ConnectivityResult.none);
