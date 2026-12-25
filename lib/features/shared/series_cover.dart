import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/design_tokens.dart';
import '../../app/providers.dart';
import '../../backends/local/local_backend.dart';
import '../../core/network/image_origins.dart';

/// First page of an imported book, for covers where pages aren't files
/// (web keeps them in Hive).
final _localCoverProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, bookId) =>
        ref.watch(localLibraryStoreProvider).getPage(bookId, 0));

/// Cover art for a series/book, with a graceful placeholder while loading
/// and a fallback icon when there's no image or it fails to load.
///
/// [imageBytes] takes priority when set - used for locally-imported comics,
/// which have no server to fetch a thumbnail URL from.
class SeriesCover extends ConsumerWidget {
  final String? imageUrl;
  final Uint8List? imageBytes;
  final Map<String, String> headers;
  final BoxFit fit;

  /// Draws the 2px ink edge every cover carries (the design system). Off for
  /// full-bleed backdrops, which aren't covers on a shelf.
  final bool framed;

  const SeriesCover({
    super.key,
    required this.imageUrl,
    this.imageBytes,
    this.headers = const {},
    this.fit = BoxFit.cover,
    this.framed = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final image = _image(ref);
    if (!framed) return image;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(border: Border.all(color: AppColors.text, width: 2)),
      child: image,
    );
  }

  Widget _image(WidgetRef ref) {
    var bytes = imageBytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: fit,
        errorBuilder: (context, error, stack) => const _CoverFallback(),
      );
    }
    final url = imageUrl;
    if (url != null && url.startsWith('$localPageScheme:')) {
      bytes = ref
          .watch(_localCoverProvider(url.substring(localPageScheme.length + 1)))
          .valueOrNull;
      if (bytes == null) return const _CoverFallback();
      return Image.memory(
        bytes,
        fit: fit,
        cacheWidth: 360,
        errorBuilder: (context, error, stack) => const _CoverFallback(),
      );
    }
    if (url == null || url.isEmpty) {
      return const _CoverFallback();
    }
    // Imported comics on desktop: page 0 straight off disk.
    if (url.startsWith('file:')) {
      return Image.file(
        File.fromUri(Uri.parse(url)),
        fit: fit,
        cacheWidth: 360,
        errorBuilder: (context, error, stack) => const _CoverFallback(),
      );
    }
    return ServerImage(
      url: url,
      headers: imageHeadersFor(url, headers),
      fit: fit,
      // Some sources' covers are 2000px and more; a grid of them decoded at
      // full size takes hundreds of MB.
      cacheWidth: framed ? 720 : 1080,
      placeholder: Container(
        color: Theme.of(ref.context).colorScheme.surfaceContainerHigh,
      ),
      fallback: const _CoverFallback(),
    );
  }
}

/// An image from a server, kept on disk so it also shows offline. On the web
/// the browser does the keeping: there, cached_network_image goes blank when
/// a picture is shown a second time (it decodes the same <img> again, and
/// Flutter empties that element when the first copy is dropped).
class ServerImage extends StatelessWidget {
  const ServerImage({
    super.key,
    required this.url,
    required this.headers,
    required this.fit,
    required this.placeholder,
    required this.fallback,
    this.cacheWidth,
  });

  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  final Widget placeholder;
  final Widget fallback;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return Image.network(
        url,
        headers: headers,
        fit: fit,
        cacheWidth: cacheWidth,
        frameBuilder: (_, child, frame, _) => frame == null ? placeholder : child,
        errorBuilder: (_, _, _) => fallback,
      );
    }
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: headers,
      fit: fit,
      memCacheWidth: cacheWidth,
      placeholder: (_, _) => placeholder,
      errorWidget: (_, _, _) => fallback,
    );
  }
}

class _CoverFallback extends StatelessWidget {
  const _CoverFallback();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      alignment: Alignment.center,
      child: Icon(
        Icons.menu_book_outlined,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        size: 32,
      ),
    );
  }
}
