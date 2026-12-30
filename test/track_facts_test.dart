import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/store.dart';
import 'package:cave_player/core/track_facts.dart';
import 'package:cave_player/core/vps/e2ee.dart';
import 'package:cave_player/core/web_info.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  String said((List<String>, String) x) => '${x.$2}: ${x.$1.join(', ')}';
  Map genre(String n, int c) => {'name': n, 'count': c};

  test('the most precise level wins, genres go by votes', () {
    final album = {'id': 'g', 'genres': [genre('rock', 2)]};
    final rec = {
      'genres': <Map>[],
      'releases': [{'release-group': album}, {'release-group': album}],
      'artist-credit': [{'artist': {'id': 'a', 'genres': [genre('pop', 9)]}}],
    };
    expect(said(TrackFacts.pickGenres([rec])), 'album: rock');
    expect(said(TrackFacts.pickGenres([{...rec, 'genres': [genre('punk', 1), genre('emo', 3)]}])), 'track: emo, punk');
    expect(said(TrackFacts.pickGenres(const [])), ': ');
  });

  test('the same recording is picked, not the first search result', () {
    Map x(int id, String title, String artist, int sec) => {'id': id, 'title': title, 'artist': {'name': artist}, 'duration': sec};
    final found = [x(1, 'Song (Remix)', 'Band', 300), x(2, 'Song', 'Cover Band', 200), x(3, 'Song (Live)', 'Band', 201), x(4, 'Song', 'Band', 202)];
    expect(WebInfoService.pickRecording(found, 'Band', 'Song', 200000), 4);
    expect(WebInfoService.pickRecording(found.take(2).toList(), 'Band', 'Song', 200000), isNull);
  });

  test('heard offline: waits in the file and is looked up later', () async {
    final dir = await Directory.systemTemp.createTemp('facts');
    addTearDown(() => dir.delete(recursive: true));
    final store = AppStore.at(dir);
    final t = Track.fromJson('t', {'t': 'Song', 'a': 'Band'});
    final off = TrackFacts(store, (a, b, {durationMs}) async => throw const SocketException('нет сети'), gap: Duration.zero);
    off.want(t);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(off.known, isEmpty);

    final asked = <String>[];
    final on = TrackFacts(store, (a, b, {durationMs}) async => (bpm: 128.0, isrc: 'USRC17607839'), gap: Duration.zero,
        client: MockClient((r) async {
      asked.add(r.url.path);
      return http.Response(jsonEncode({'recordings': [{'genres': [genre('house', 4)]}]}), 200);
    }));
    await on.run();
    expect(asked, ['/ws/2/isrc/USRC17607839']);
    expect(on.known['t']!.bpm, 128.0);
    expect(on.known['t']!.genres, ['house']);
    expect(on.known['t']!.level, 'track');
    final again = TrackFacts(store, (a, b, {durationMs}) async => fail('уже известно'), gap: Duration.zero);
    await again.run();
    expect(again.known['t']!.bpm, 128.0);
  });

  test('a file sealed and opened in the background is the same; a damaged one is refused', () async {
    final dir = await Directory.systemTemp.createTemp('seal');
    addTearDown(() => dir.delete(recursive: true));
    final root = Uint8List.fromList(List.generate(32, (i) => i));
    final data = Uint8List.fromList(List.generate(600000, (i) => i * 7 % 251));
    String at(String n) => '${dir.path}${Platform.pathSeparator}$n';
    await File(at('plain')).writeAsBytes(data);
    await sealFileInBackground(root, 'id-1', at('plain'), at('sealed'));
    await unsealFileInBackground(root, 'id-1', at('sealed'), at('open'));
    expect(await File(at('open')).readAsBytes(), data);
    final bad = await File(at('sealed')).readAsBytes()..[300000] ^= 1;
    await File(at('bad')).writeAsBytes(bad);
    await expectLater(unsealFileInBackground(root, 'id-1', at('bad'), at('open2')), throwsA(anything));
  });
}
