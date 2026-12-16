import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/core/models.dart';

LibraryData withTrack() => LibraryData()
  ..apply({
    'op': 'upsertTracks',
    'tracks': {
      't1': {'s': 'src', 't': 'Песня', 'a': 'Исполнитель', 'al': 'Альбом', 'm': '2026-01-01', 'sz': 100},
    },
  });

void main() {
  test('explicit release survives renaming, reloading and rescanning',(){
    final library=withTrack();
    final original=library.tracks['t1']!.toJson();
    library.apply({'op':'setMeta','meta':{'t1':{'release':'chosen','al':'Новое название','aa':'Сборник'}}});
    final restored=LibraryData.fromJson(library.toJson());
    expect(restored.tracks['t1']!.albumKey,'chosen');
    restored.apply({'op':'upsertTracks','tracks':{'t1':original}});
    expect(restored.tracks['t1']!.albumKey,'chosen');
    expect(restored.tracks['t1']!.artist,'Исполнитель');
    expect(restored.tracks['t1']!.album,'Новое название');
    restored.apply({'op':'setMeta','meta':{'t1':{'release':''}}});
    expect(restored.tracks['t1']!.albumKey,isNot('chosen'));
  });
  playlistDateTests();
  test('playlist description survives round trip and can be cleared', () {
    final d = LibraryData();
    d.apply({'op': 'setMeta', 'meta': {'pl:p': {'description': 'Строка 1\nСтрока 2', 'cv': 'cover'}}});
    final restored = LibraryData.fromJson(d.toJson());
    expect(restored.edits['pl:p']!['description'], 'Строка 1\nСтрока 2');
    restored.apply({'op': 'setMeta', 'meta': {'pl:p': {'description': ''}}});
    expect(LibraryData.fromJson(restored.toJson()).edits['pl:p']!['description'], '');
    expect(restored.edits['pl:p']!['cv'], 'cover');
  });
  group('данные беты хранятся в edits', () {
    test('длительность и обложка трека накладываются на трек', () {
      final d = withTrack();
      expect(d.tracks['t1']!.durationMs, isNull);
      d.apply({
        'op': 'setMeta',
        'meta': {
          't1': {'d': '183000', 'cv': 'fileX'},
        },
      });
      expect(d.tracks['t1']!.durationMs, 183000);
      expect(d.tracks['t1']!.customCover, 'fileX');
      expect(d.tracks['t1']!.hasCover, isTrue);
    });

    test('пустая обложка и ноль — значит «нет»', () {
      final d = withTrack();
      d.apply({
        'op': 'setMeta',
        'meta': {
          't1': {'d': '0', 'cv': ''},
        },
      });
      expect(d.tracks['t1']!.durationMs, isNull);
      expect(d.tracks['t1']!.customCover, isNull);
      expect(d.tracks['t1']!.hasCover, isFalse);
    });

    test('правки переживают сохранение и перезагрузку файла', () {
      final d = withTrack();
      d.apply({
        'op': 'setMeta',
        'meta': {
          't1': {'d': '5000', 'cv': 'c1', 'a': 'Другой'},
          'album:a\u0001b': {'cv': 'albumCover'},
          'pl:p1': {'cv': 'plCover'},
          'u:me@x.y': {'fa:artist': '1'},
        },
      });
      final back = LibraryData.fromJson(d.toJson());
      expect(back.tracks['t1']!.durationMs, 5000);
      expect(back.tracks['t1']!.customCover, 'c1');
      expect(back.tracks['t1']!.artist, 'Другой');
      expect(back.edits['album:a\u0001b']!['cv'], 'albumCover');
      expect(back.edits['pl:p1']!['cv'], 'plCover');
      expect(back.edits['u:me@x.y']!['fa:artist'], '1');
    });

    test('новый скан файла не стирает правки', () {
      final d = withTrack();
      d.apply({
        'op': 'setMeta',
        'meta': {
          't1': {'d': '777'},
        },
      });
      d.apply({
        'op': 'upsertTracks',
        'tracks': {
          't1': {'s': 'src', 't': 'Песня', 'm': '2026-02-02', 'sz': 120},
        },
      });
      expect(d.tracks['t1']!.durationMs, 777);
    });

    test('повтор операции ничего не ломает', () {
      final d = withTrack();
      final op = {
        'op': 'setMeta',
        'meta': {
          't1': {'d': '42'},
        },
      };
      d.apply(op);
      d.apply(op);
      expect(d.tracks['t1']!.durationMs, 42);
    });
  });
}

void playlistDateTests() {
  group('дата добавления в плейлист', () {
    LibraryData withPl() => LibraryData()
      ..apply({
        'op': 'createPlaylist',
        'playlist': {'id': 'p', 'name': 'P', 'by': 'me', 'at': 1000, 'items': <String>[]},
      });

    test('время добавления пишется в edits и не затирается повтором', () {
      final d = withPl();
      d.apply({'op': 'addToPlaylist', 'id': 'p', 'items': ['a', 'b'], 'at': 5000});
      d.apply({'op': 'addToPlaylist', 'id': 'p', 'items': ['a'], 'at': 9000});
      expect(d.edits['pl:p']!['t:a'], '5000');
      expect(d.edits['pl:p']!['t:b'], '5000');
      expect(d.playlists.single.items, ['a', 'b']);
    });

    test('без времени в операции ничего не пишется, при удалении трека ключ уходит', () {
      final d = withPl();
      d.apply({'op': 'addToPlaylist', 'id': 'p', 'items': ['a']});
      expect(d.edits['pl:p'], isNull);
      d.apply({'op': 'addToPlaylist', 'id': 'p', 'items': ['b'], 'at': 7});
      d.apply({'op': 'removeFromPlaylist', 'id': 'p', 'track': 'b'});
      expect(d.edits['pl:p']!.containsKey('t:b'), isFalse);
    });

    test('время переживает сохранение библиотеки', () {
      final d = withPl()..apply({'op': 'addToPlaylist', 'id': 'p', 'items': ['a'], 'at': 42});
      expect(LibraryData.fromJson(d.toJson()).edits['pl:p']!['t:a'], '42');
    });
  });
}
