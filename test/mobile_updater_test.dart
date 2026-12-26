import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/mobile/mobile_updater.dart';

Map<String, dynamic> release(String tag, String name, {
  bool draft = false, bool prerelease = true, bool apk = true,
}) => {
  'tag_name': tag, 'name': name, 'draft': draft, 'prerelease': prerelease,
  'body': 'Notes\nCo-Authored-By: Test',
  'assets': [
    if (apk) {
      'name': 'CaveyPlayer.apk', 'state': 'uploaded',
      'browser_download_url': 'https://github.com/example/releases/download/$tag/CaveyPlayer.apk',
      'digest': 'sha256:abc', 'size': 100,
    },
  ],
};

void main() {
  test('stable and test channels are isolated, only published APKs count', () {
    final releases = [
      release('android-v1.1.124', 'Android 1.1.124'),
      release('android-test-mobile-beta-android-v1.1.125', 'Android тест 1.1.125 (mobile/beta-android)'),
      release('android-test-mobile-beta-android-v1.1.129', 'Android тест 1.1.129 (mobile/beta-android)', draft: true),
      release('android-test-mobile-beta-android-v1.1.128', 'Android тест 1.1.128 (mobile/beta-android)', apk: false),
      release('android-test-mobile-beta-android-v1.1.130', 'Android тест 1.1.130 (mobile/other)'),
      release('android-test-mobile-beta-android-v1.1.131', 'Android тест 1.1.131 (mobile/beta-android)', prerelease: false),
      release('v0.5.0', 'Windows'),
    ];
    final stable = MobileUpdater.buildsFrom(releases, tests: false);
    final tests = MobileUpdater.buildsFrom(releases, tests: true);
    expect(stable.single.version, '1.1.124');
    expect(stable.single.isTest, false);
    expect(tests.single.version, '1.1.125');
    expect(tests.single.branch, 'mobile/beta-android');
    expect(tests.single.notes, 'Notes');
    expect(tests.single.sha256, 'abc');
  });

  test('latest per branch and current channel selection', () {
    final builds = MobileUpdater.buildsFrom([
      release('android-test-mobile-beta-android-v1.1.99', 'Android тест 1.1.99 (mobile/beta-android)'),
      release('android-test-mobile-beta-android-v1.1.125', 'Android тест 1.1.125 (mobile/beta-android)'),
      release('android-test-mobile-next-v1.1.126', 'Android тест 1.1.126 (mobile/next)'),
    ], tests: true);
    expect(builds.map((b) => b.version), ['1.1.126', '1.1.125']);
    expect(MobileUpdater.buildForChannel(builds, 'mobile/beta-android')!.version, '1.1.125');
    expect(MobileUpdater.buildForChannel(builds, ''), isNull);
    expect(MobileUpdater.isUpgrade(builds.last, '1.1.124'), true);
    expect(MobileUpdater.isUpgrade(builds.last, '1.1.125'), false);
    expect(MobileUpdater.isUpgrade(builds.last, '1.1.126'), false);
  });
}
