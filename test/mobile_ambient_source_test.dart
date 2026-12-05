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
