import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/design_tokens.dart';
import '../../app/providers.dart';
import '../shared/back_button.dart';
import '../shared/error_state.dart';
import '../../core/backend/reader_backend.dart';
import '../../core/downloads/download_manager.dart';
import '../../core/downloads/download_models.dart';
import '../../core/downloads/download_store.dart';

enum _DlTab { queue, onDevice, acquisition }

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  // Nothing left to fetch: open on what there is to read.
  late _DlTab _tab = () {
    final tasks = ref.read(downloadStoreProvider).listTasks();
    return tasks.isNotEmpty && tasks.every((t) => t.state == DownloadState.done)
        ? _DlTab.onDevice
        : _DlTab.queue;
  }();

  /// Opens a finished chapter, or its title, on the server it came from:
  /// both screens ask the active server, which may be another one.
  Future<void> _open(DownloadTask t, {bool chapter = false}) async {
    await activateServer(ref, t.serverId);
    if (!mounted) return;
    context.push(chapter
        ? '/read/${Uri.encodeComponent(t.bookId)}'
        : '/series/${Uri.encodeComponent(t.seriesId)}');
  }

  @override
  Widget build(BuildContext context) {
    final queueAsync = ref.watch(downloadQueueProvider);
    final backendAsync = ref.watch(activeBackendProvider);
    final allBackends =
        ref.watch(allBackendsProvider).valueOrNull ?? const <ReaderBackend>[];
    final manager = ref.watch(downloadManagerProvider);
    final store = ref.watch(downloadStoreProvider);

    return Scaffold(
      backgroundColor: AppColors.page,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
              child: Row(
                children: [
                  const AppBackButton(),
                  const SizedBox(width: 12),
                  Text('Downloads', style: AppText.largeTitle()),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: AppColors.fillSubtle,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Row(
                  children: [
                    _TabButton(
                      label: 'Queue',
                      active: _tab == _DlTab.queue,
                      onTap: () => setState(() => _tab = _DlTab.queue),
                    ),
                    _TabButton(
                      label: 'On device',
                      active: _tab == _DlTab.onDevice,
                      onTap: () => setState(() => _tab = _DlTab.onDevice),
                    ),
                    _TabButton(
                      label: 'Acquiring',
                      active: _tab == _DlTab.acquisition,
                      onTap: () => setState(() => _tab = _DlTab.acquisition),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Expanded(
              child: switch (_tab) {
                _DlTab.queue => _QueueTab(
                  queueAsync: queueAsync,
                  manager: manager,
                  backend: backendAsync.valueOrNull,
                  backends: allBackends,
                  store: store,
                  onRead: (t) => _open(t, chapter: true),
                ),
                _DlTab.onDevice => _OnDeviceTab(store: store, onOpen: _open),
                _DlTab.acquisition => const _AcquisitionTab(),
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _TabButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: active ? AppColors.fillSubtle : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: AppText.body(
                size: 12.5,
                weight: FontWeight.w600,
                color: active ? AppColors.textAlt : AppColors.text45,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QueueTab extends StatefulWidget {
  final AsyncValue<List<DownloadTask>> queueAsync;
  final DownloadManager manager;
  final ReaderBackend? backend;

  /// Every configured server: a queued book must resume against the server
  /// it came from, not whichever one happens to be active.
  final List<ReaderBackend> backends;
  final DownloadStore store;
  final ValueChanged<DownloadTask> onRead;

  const _QueueTab({
    required this.queueAsync,
    required this.manager,
    required this.backend,
    required this.backends,
    required this.store,
    required this.onRead,
  });

  @override
  State<_QueueTab> createState() => _QueueTabState();
}

class _QueueTabState extends State<_QueueTab> {
  DownloadManager get manager => widget.manager;

  Future<void> _set(Future<void> Function(bool) save, bool value) async {
    await save(value);
    if (mounted) setState(() {});
  }

  ReaderBackend? _backendFor(DownloadTask t) =>
      widget.backends.where((b) => b.config.id == t.serverId).firstOrNull ??
      widget.backend;

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return widget.queueAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, st) => Center(
        child: Text('$e', style: AppText.body(color: AppColors.text60)),
      ),
      data: (tasks) {
        final active = tasks
            .where(
              (t) =>
                  t.state == DownloadState.running ||
                  t.state == DownloadState.queued,
            )
            .length;
        final failed = tasks
            .where((t) => t.state == DownloadState.failed)
            .length;
        final pending = tasks
            .where(
              (t) =>
                  t.state == DownloadState.running ||
                  t.state == DownloadState.queued ||
                  t.state == DownloadState.paused,
            )
            .toList();
        final finished = tasks.where((t) => !pending.contains(t)).toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Row(
              children: [
                Expanded(
                  child: _StatCard(value: '$active', label: 'DOWNLOADING'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _StatCard(
                    value: '$failed',
                    label: 'FAILED',
                    valueColor: failed > 0 ? AppColors.dangerText : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                children: [
                  _SettingRow(
                    title: 'Wi-Fi only',
                    help: 'Pause the queue on cellular',
                    value: store.wifiOnly,
                    onChanged: (v) => _set(store.setWifiOnly, v),
                  ),
                  // The web app has no new-chapter check to start them.
                  if (!kIsWeb)
                    _SettingRow(
                      title: 'Download new chapters',
                      help: 'For series you are reading, when the app is open',
                      value: store.autoDownload,
                      onChanged: (v) => _set(store.setAutoDownload, v),
                    ),
                  _SettingRow(
                    title: 'Delete after reading',
                    help: 'Removes a download once you close it at the end',
                    value: store.deleteAfterReading,
                    onChanged: (v) => _set(store.setDeleteAfterReading, v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text(
                    'Nothing queued.',
                    style: AppText.body(color: AppColors.text45),
                  ),
                ),
              )
            else
              Row(
                children: [
                  Text('IN THE QUEUE', style: AppText.sectionLabel()),
                  const Spacer(),
                  if (failed > 0)
                    TextButton(
                      onPressed: manager.clearFailed,
                      child: Text(
                        'Clear failed',
                        style: AppText.body(
                          size: 12,
                          color: AppColors.dangerText,
                        ),
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 10),
            // Waiting and running books can be dragged into a new order.
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: pending.length,
              onReorderItem: (oldIndex, newIndex) {
                final ids = pending.map((t) => t.bookId).toList();
                ids.insert(newIndex, ids.removeAt(oldIndex));
                manager.reorder(ids);
              },
              itemBuilder: (context, i) {
                final task = pending[i];
                final b = _backendFor(task);
                return KeyedSubtree(
                  key: ValueKey(task.bookId),
                  child: _TaskCard(
                    task: task,
                    leading: ReorderableDragStartListener(
                      index: i,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Icon(
                          Icons.drag_indicator_rounded,
                          size: 20,
                          color: AppColors.text45,
                        ),
                      ),
                    ),
                    onPause: () => manager.pause(task.bookId),
                    onResume: b == null
                        ? null
                        : () => manager.resume(task.bookId, b),
                    onRetry: b == null
                        ? null
                        : () => manager.retry(task.bookId, b),
                    onCancel: () => manager.cancel(task.bookId),
                    onMoveToTop: i == 0
                        ? null
                        : () => manager.moveToTop(task.bookId),
                  ),
                );
              },
            ),
            for (final task in finished)
              Builder(
                builder: (context) {
                  final b = _backendFor(task);
                  return _TaskCard(
                    task: task,
                    onTap: task.state == DownloadState.done
                        ? () => widget.onRead(task)
                        : null,
                    onPause: () => manager.pause(task.bookId),
                    onResume: b == null
                        ? null
                        : () => manager.resume(task.bookId, b),
                    onRetry: b == null
                        ? null
                        : () => manager.retry(task.bookId, b),
                    onCancel: () => manager.cancel(task.bookId),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

class _SettingRow extends StatelessWidget {
  final String title;
  final String help;
  final bool value;
  final ValueChanged<bool> onChanged;
  const _SettingRow({
    required this.title,
    required this.help,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppText.body(size: 14, weight: FontWeight.w500),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    help,
                    style: AppText.body(size: 10.5, color: AppColors.text45),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Switch.adaptive(
              value: value,
              onChanged: onChanged,
              activeThumbColor: Colors.white,
              activeTrackColor: AppColors.accent,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String value;
  final String label;
  final Color? valueColor;
  const _StatCard({required this.value, required this.label, this.valueColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: AppText.heading(size: 20, color: valueColor)),
          const SizedBox(height: 6),
          Text(label, style: AppText.mono(size: 9.5)),
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  final DownloadTask task;
  final VoidCallback onPause;
  final VoidCallback? onResume;
  final VoidCallback? onRetry;
  final VoidCallback onCancel;

  /// Drag handle, only for items that can be reordered.
  final Widget? leading;
  final VoidCallback? onMoveToTop;

  /// Reads the chapter; only for finished ones.
  final VoidCallback? onTap;

  const _TaskCard({
    required this.task,
    required this.onPause,
    required this.onResume,
    required this.onRetry,
    required this.onCancel,
    this.leading,
    this.onMoveToTop,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final card = _card();
    if (onTap == null) return card;
    return Semantics(
      button: true,
      label: 'Read ${task.title}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: card,
      ),
    );
  }

  Widget _card() {
    final isFailed = task.state == DownloadState.failed;
    final isDone = task.state == DownloadState.done;
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: isFailed
            ? AppColors.danger.withValues(alpha: 0.07)
            : AppColors.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isFailed
              ? AppColors.danger.withValues(alpha: 0.22)
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ?leading,
              Expanded(
                child: Text(
                  task.seriesTitle.isEmpty
                      ? task.title
                      : '${task.seriesTitle}  ${task.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.body(size: 14, weight: FontWeight.w500),
                ),
              ),
              _actionButton(),
              if (task.state != DownloadState.done)
                PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: AppColors.text60,
                  ),
                  onSelected: (v) =>
                      v == 'top' ? onMoveToTop?.call() : onCancel(),
                  itemBuilder: (context) => [
                    if (onMoveToTop != null)
                      const PopupMenuItem(
                        value: 'top',
                        child: Text('Move to top'),
                      ),
                    const PopupMenuItem(value: 'remove', child: Text('Remove')),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            isFailed
                ? AppErrorState.errorHeadline(task.error ?? '')
                : isDone
                ? '${task.totalPages} PAGES · ON DEVICE · TAP TO READ'
                : '${task.downloadedPages} / ${task.totalPages} PAGES · ${task.state.name.toUpperCase()}',
            style: AppText.mono(
              size: 9.5,
              color: isFailed ? AppColors.dangerText : AppColors.text45,
            ),
          ),
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: task.progress,
              minHeight: 3,
              backgroundColor: AppColors.track,
              valueColor: AlwaysStoppedAnimation(
                isFailed ? AppColors.danger : AppColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionButton() {
    switch (task.state) {
      case DownloadState.running:
      case DownloadState.queued:
        return _MiniIconButton(icon: Icons.pause_rounded, onTap: onPause);
      case DownloadState.paused:
        return _MiniIconButton(icon: Icons.play_arrow_rounded, onTap: onResume);
      case DownloadState.failed:
        return _RetryChip(onTap: onRetry);
      case DownloadState.done:
        return _MiniIconButton(icon: Icons.delete_outline, onTap: onCancel);
    }
  }
}

class _MiniIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  const _MiniIconButton({required this.icon, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.fillSubtle,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Icon(icon, size: 15, color: AppColors.text),
        ),
      ),
    );
  }
}

class _RetryChip extends StatelessWidget {
  final VoidCallback? onTap;
  const _RetryChip({this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.danger.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            'Retry',
            style: AppText.body(
              size: 11.5,
              weight: FontWeight.w600,
              color: AppColors.dangerText,
            ),
          ),
        ),
      ),
    );
  }
}

class _OnDeviceTab extends StatefulWidget {
  final DownloadStore store;
  final ValueChanged<DownloadTask> onOpen;
  const _OnDeviceTab({required this.store, required this.onOpen});

  @override
  State<_OnDeviceTab> createState() => _OnDeviceTabState();
}

class _OnDeviceTabState extends State<_OnDeviceTab> {
  @override
  Widget build(BuildContext context) {
    // Only finished downloads: unfinished ones are in the Queue tab.
    final tasks = widget.store
        .listTasks()
        .where((t) => t.state == DownloadState.done)
        .toList();
    final seriesIds = tasks.map((t) => t.seriesId).toSet().toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _formatBytes(widget.store.totalSize),
                style: AppText.heading(size: 22),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('ON DEVICE', style: AppText.mono(size: 10)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (seriesIds.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text(
                'No downloads yet.',
                style: AppText.body(color: AppColors.text45),
              ),
            ),
          )
        else
          Text('BY SERIES', style: AppText.sectionLabel()),
        const SizedBox(height: 10),
        for (final seriesId in seriesIds) ...[
          Builder(
            builder: (context) {
              final size = widget.store.sizeForSeries(seriesId);
              final seriesTasks = tasks.where((t) => t.seriesId == seriesId);
              final count = seriesTasks.length;
              final title = seriesTasks.first.seriesTitle;
              return Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: Material(
                  color: AppColors.card,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: AppColors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    // The series page lists these chapters, offline too.
                    onTap: () => widget.onOpen(seriesTasks.first),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title.isEmpty ? 'Series $seriesId' : title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppText.body(
                                    size: 14,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '$count ${count == 1 ? 'CHAPTER' : 'CHAPTERS'} · ${_formatBytes(size)}',
                                  style: AppText.mono(size: 9.5),
                                ),
                              ],
                            ),
                          ),
                          _MiniIconButton(
                            icon: Icons.delete_outline,
                            onTap: () async {
                              await widget.store.clearSeries(seriesId);
                              if (mounted) setState(() {});
                            },
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right,
                            size: 20,
                            color: AppColors.text45,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unitIndex = 0;
    while (value >= 1024 && unitIndex < units.length - 1) {
      value /= 1024;
      unitIndex++;
    }
    return '${value.toStringAsFixed(1)} ${units[unitIndex]}';
  }
}

class _AcquisitionTab extends StatelessWidget {
  const _AcquisitionTab();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        InkWell(
          onTap: () => context.push('/settings/kapowarr'),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.text, width: 2),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Kapowarr',
                        style: AppText.body(size: 15, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'READ-ONLY ACQUISITION STATUS',
                        style: AppText.mono(size: 9.5, color: AppColors.text45),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 20, color: AppColors.text45),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
