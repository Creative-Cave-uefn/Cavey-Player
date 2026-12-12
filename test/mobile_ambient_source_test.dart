import 'package:cave_player/mobile/mobile_ambient.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Profile and collection owners take precedence over a playing track', () {
    String? owner(List<String> stack) =>
        selectMobileAmbientOwner(stack, (item) => item != 'track' && item != 'player');
    expect(owner([]), isNull);
    expect(owner(['track']), 'track');
    expect(owner(['track', 'profile']), 'profile');
    expect(owner(['track', 'profile', 'player']), 'profile');
    expect(owner(['track', 'profile', 'album', 'player']), 'album');
    expect(owner(['track', 'profile', 'playlist', 'player']), 'playlist');
    expect(owner(['track', 'profile']), 'profile');
    expect(owner(['track']), 'track');
  });

  test('Explicit playback sheet follows the song and restores context when closed', () {
    String? owner(List<String> stack) => selectMobileAmbientOwner(
      stack, (item) => item == 'profile' || item == 'album' || item == 'playlist',
      preferTrack: (item) => item == 'player' || item == 'account',
    );
    expect(owner(['track', 'profile', 'player']), 'player');
    expect(owner(['track', 'album', 'account']), 'account');
    expect(owner(['track', 'playlist', 'player', 'profile']), 'profile');
    expect(owner(['track', 'album']), 'album');
    expect(owner(['track']), 'track');
    expect(owner([]), isNull);
  });

  test('A delayed banner replaces avatar or color after cached bytes arrive', () {
    bool refresh(String? shown, Map<String, int?> failed, Map<String, int> available) =>
        shouldRefreshAmbientFile(
          currentKey: shown,
          files: const ['banner', 'avatar'],
          failedVersions: failed,
          availableVersion: (id) => available[id],
        );
    expect(refresh('ambient-color:green', {'banner': null}, {}), isFalse);
    expect(refresh('ambient-color:green', {'banner': null}, {'banner': 1}), isTrue);
    expect(refresh('ambient-file:avatar', {'banner': null}, {'banner': 1, 'avatar': 2}), isTrue);
    expect(refresh('ambient-file:banner', {}, {'avatar': 2}), isFalse);
    expect(refresh('ambient-color:green', {'banner': 1}, {'banner': 1}), isFalse);
    expect(refresh('ambient-color:green', {'banner': 1}, {'banner': 3}), isTrue);
  });

  test('Profile source orders banner then avatar with a color fallback', () {
    final source = MobileAmbientSource.profile('friend', banner: 'banner', avatar: 'avatar', color: Colors.blue);
    expect(source.files, ['banner', 'avatar']);
    expect(source.color, Colors.blue);
    expect(MobileAmbientSource.profile('friend', avatar: 'avatar', color: Colors.blue).files, ['avatar']);
    expect(MobileAmbientSource.profile('friend', banner: '', color: Colors.blue).files, isEmpty);
    expect(MobileAmbientSource.profile('friend', banner: 'same', avatar: 'same', color: Colors.blue).files, ['same']);
    expect(source.key, isNot(MobileAmbientSource.profile('friend', banner: 'new', avatar: 'avatar', color: Colors.blue).key));
  });
}
