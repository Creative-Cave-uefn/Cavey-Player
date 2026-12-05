enum DeezerCatalogKind { track, album, playlist }

class DeezerCatalogLink {
  const DeezerCatalogLink(this.kind, this.id);
  final DeezerCatalogKind kind;
  final int id;

  Uri get uri => Uri.https('www.deezer.com', '/${kind.name}/$id');

  /// Only official public catalog IDs. No cookies, session tokens or arbitrary
  /// redirect URLs are sent to the catalog API.
  static DeezerCatalogLink? parse(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty ||
        uri.port != 443 || !const {'deezer.com', 'www.deezer.com'}.contains(uri.host.toLowerCase())) return null;
    final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    if (parts.length == 3 && RegExp(r'^[a-z]{2}(?:-[a-z]{2})?$', caseSensitive: false).hasMatch(parts.first)) {
      parts.removeAt(0);
    }
    if (parts.length != 2 || !RegExp(r'^[0-9]+$').hasMatch(parts[1])) return null;
    final id = int.tryParse(parts[1]);
    if (id == null || id <= 0) return null;
    for (final kind in DeezerCatalogKind.values) {
      if (kind.name == parts[0]) return DeezerCatalogLink(kind, id);
    }
    return null;
  }
}
