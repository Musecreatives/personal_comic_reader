/// Login headers only ever go to the user's own servers. A cover can be a
/// link to an outside site (a cover picked from AniList or MangaDex), and
/// sending a server's login with it would hand that login to the site.
///
/// Every server's address is registered when its backend is built
/// (`buildBackend`); [imageHeadersFor] drops the headers for anything else.
final Set<String> _serverOrigins = {};

/// Each server's own login headers by its address, for covers shown where
/// only the link is known (search results, source shelves).
final Map<String, Map<String, String>> _serverHeaders = {};

/// Signing out: forget every server's login.
void forgetImageLogins() {
  _serverOrigins.clear();
  _serverHeaders.clear();
}

void trustImageOrigin(String baseUrl, [Map<String, String> headers = const {}]) {
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || !uri.hasScheme) return;
  _serverOrigins.add(uri.origin);
  _serverHeaders[baseUrl.replaceFirst(RegExp(r'/+$'), '')] = headers;
}

/// [headers] when [url] is on a registered server, otherwise none. With no
/// [headers] given, that server's own are used. The
/// comparison is on the full origin (scheme, host and port), so a
/// look-alike host such as `myserver.evil.example` gets nothing.
Map<String, String> imageHeadersFor(String url, Map<String, String> headers) {
  if (headers.isEmpty) {
    // The slash keeps `host.evil.example` and `/komga2` from matching.
    for (final e in _serverHeaders.entries) {
      if (url.startsWith('${e.key}/')) return e.value;
    }
    return const {};
  }
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return const {};
  return _serverOrigins.contains(uri.origin) ? headers : const {};
}
