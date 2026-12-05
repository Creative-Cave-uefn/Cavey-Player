import 'package:cave_player/core/deezer_catalog_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parse only public Deezer catalog links', () {
    final link = DeezerCatalogLink.parse('https://www.deezer.com/de/track/123?utm_source=share')!;
    expect(link.kind, DeezerCatalogKind.track);
    expect(link.id, 123);
    expect(link.uri.toString(), 'https://www.deezer.com/track/123');
    expect(DeezerCatalogLink.parse('https://deezer.com/album/456')?.kind, DeezerCatalogKind.album);
    expect(DeezerCatalogLink.parse('https://deezer.com/playlist/789')?.kind, DeezerCatalogKind.playlist);
    for (final invalid in ['https://deezer.com.evil.example/track/123', 'http://deezer.com/track/123', 'https://user@deezer.com/track/123', 'https://deezer.com:123/track/123', 'https://deezer.com/track/-1', 'https://deezer.com/track/0', 'https://deezer.com/track/1/other']) {
      expect(DeezerCatalogLink.parse(invalid), isNull, reason: invalid);
    }
  });
}
