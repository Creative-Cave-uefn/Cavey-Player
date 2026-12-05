import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('cavey_store'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a cache written from the downloaded bytes reads back like an encoded one', () async {
    final store = AppStore.at(dir);
    final library = {
      'tracks': {
        for (var i = 0; i < 5000; i++) 'id$i': {'t': 'Трек $i', 'a': 'Исполнитель «$i»', 'n': i}
      },
    };
    final raw = utf8.encode(jsonEncode(library));
    expect(raw.length, greaterThan(200000)); // большой файл разбирается в фоне
    await store.writeJsonParts('cache.json', [
      '{"hub":${jsonEncode('hub-1')},"modified":${jsonEncode(null)},"data":',
      raw,
      '}',
    ]);
    final back = await store.readJson('cache.json') as Map;
    expect(back['hub'], 'hub-1');
    expect(back['modified'], isNull);
    expect(back['data'], library);
  });

  test('small files still round-trip through writeJson', () async {
    final store = AppStore.at(dir);
    await store.writeJson('s.json', {'a': [1, 'б']});
    expect(await store.readJson('s.json'), {'a': [1, 'б']});
  });
}
