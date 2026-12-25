import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/design_tokens.dart';
import '../../app/providers.dart';
import '../../core/downloads/download_models.dart';
import '../debug/report_sheet.dart';

/// Consistent "something went wrong" state used across screens: a short,
/// human-readable cause plus a retry action. Raw exception text goes in the
/// expandable detail, not the headline - nobody wants to read a stack trace
/// to know what to do next.
class AppErrorState extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;

  const AppErrorState({super.key, required this.error, this.onRetry});

  String get _headline => errorHeadline(error);

  /// A short, human cause for [error], for anywhere an error is shown
  /// (notices, snackbars), with the raw text kept secondary.
  static String errorHeadline(Object error) {
    if (error is DioException) {
      final status = error.response?.statusCode ?? 0;
      if (status == 404) return 'No longer on the server';
      // 502-504, and Cloudflare's own 52x: the way there works, it doesn't.
      if (status == 530 || status >= 502 && status <= 526) {
        return "The server isn't running";
      }
      if (status == 0 && error.type == DioExceptionType.connectionError) {
        return "Can't reach the server";
      }
    }
    final msg = error.toString().toLowerCase();
    if (msg.contains('socketexception') ||
        msg.contains('connection refused') ||
        msg.contains('connection error') ||
        msg.contains('failed host lookup')) {
      return "Can't reach the server";
    }
    if (msg.contains('401') || msg.contains('unauthorized')) {
      return 'Sign-in failed';
    }
    if (msg.contains('timeout') || msg.contains('timed out')) {
      return 'The server took too long to respond';
    }
    if (msg.contains('certificate') || msg.contains('handshake')) {
      return 'TLS certificate problem';
    }
    // Saved errors (failed downloads) are only text by now.
    if (msg.contains('status code of 404')) return 'No longer on the server';
    if (msg.contains('not a page')) {
      return "The server sent something that isn't a page";
    }
    return 'Something went wrong';
  }

  /// Downloads don't need the server that just failed. False where the app's
  /// stores aren't set up (startup, widget tests).
  static bool _hasDownloads(BuildContext context) {
    try {
      return ProviderScope.containerOf(context, listen: false)
          .read(downloadStoreProvider)
          .listTasks()
          .any((t) => t.state == DownloadState.done);
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // the design system "Errors": a 2px danger edge, an alert icon and a bold label
    // in danger colour, then the plain-language detail in ink.
    return Center(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(20),
        constraints: const BoxConstraints(maxWidth: 420),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.dangerText, width: 2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: AppColors.dangerText),
            const SizedBox(height: 14),
            Text(_headline,
                textAlign: TextAlign.center,
                style: AppText.body(
                    size: 15, weight: FontWeight.w700, color: AppColors.dangerText)),
            const SizedBox(height: 8),
            Text('$error',
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: AppText.body(size: 11.5, color: AppColors.text45)),
            if (onRetry != null) ...[
              const SizedBox(height: 18),
              FilledButton.tonal(
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.fillSubtle,
                  foregroundColor: AppColors.text,
                ),
                child: const Text('Retry'),
              ),
            ],
            if (_hasDownloads(context))
              TextButton(
                onPressed: () => context.push('/settings/downloads'),
                child: Text('Read your downloads',
                    style: AppText.body(
                        size: 14, weight: FontWeight.w600, color: AppColors.accentLink)),
              ),
            TextButton(
              onPressed: () => showReportSheet(context, error: error),
              child: Text('Report this',
                  style: AppText.body(size: 12.5, color: AppColors.text45)),
            ),
          ],
        ),
      ),
    );
  }
}
