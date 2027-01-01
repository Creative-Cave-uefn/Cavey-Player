import 'package:cave_player/core/cloud/vps_accounts.dart';
import 'package:cave_player/mobile/mobile_vps_login.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:cave_player/core/auth.dart';
import 'package:cave_player/core/drive.dart';
import 'package:cave_player/core/library.dart';
import 'package:cave_player/core/store.dart';
import 'package:cave_player/mobile_main.dart' show MobileServices;

class _Accounts extends Fake implements VpsAccountManager {
  @override
  Account get primary => Account(email: 'a', name: 'A', refreshToken: '');
  @override
  String? savedKey;
  @override
  Never? get session => null;
  String? received;
  @override
  Future<void> signInPassword(
      String server, String login, String password, String key) async {
    received = key;
  }
}

class _Library extends Fake implements LibraryController {
  @override
  bool get hasHub => false;
  @override
  Future<void> saveSettings() async {}
  String? joined;
  @override
  Future<void> joinHub(String id) async {
    joined = id;
  }
}

class _Drive extends Fake implements DriveApi {
  int attempts = 0;
  @override
  Future<List<Map<String, dynamic>>> findLibraries(String email) async {
    if (++attempts == 1) throw DriveException(503, 'offline');
    return [
      {
        'size': '20',
        'parents': ['empty']
      },
      {
        'size': '110',
        'parents': ['music']
      },
    ];
  }
}

class _Phone extends Fake implements MobileServices {
  @override
  final settings = Settings()
    ..vpsServer = 'https://script.google.com/macros/s/test/exec';
  @override
  final _Accounts accounts = _Accounts();
  @override
  final _Library library = _Library();
  @override
  final drive = _Drive();
}

void main() {
  const gateway = 'https://script.google.com/macros/s/test/exec';
  final key = 'a1' * 32;
  final link = VpsInvite(gateway, 'b' * 64, key).link;
  testWidgets('Direct sign-in is first, a saved key needs just two fields',
      (tester) async {
    for (final saved in [false, true]) {
      final phone = _Phone();
      if (saved) phone.accounts.savedKey = key;
      await tester.pumpWidget(
          MaterialApp(home: VpsLogin(key: UniqueKey(), services: phone)));
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(saved ? 2 : 3));
      await tester.enterText(fields.at(0), 'listener');
      await tester.enterText(fields.at(1), 'test-only');
      if (!saved) await tester.enterText(fields.at(2), link);
      final enter = find.text('Войти в Cavey');
      await tester.ensureVisible(enter);
      await tester.pumpAndSettle();
      await tester.tap(enter);
      await tester.pumpAndSettle();
      expect(phone.accounts.received, key);
    }
  });
  testWidgets('Gateway retry uses authenticated catalog, without a Drive link',
      (tester) async {
    final phone = _Phone();
    await tester.pumpWidget(MaterialApp(home: CaveyConnect(services: phone)));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Подключи музыку'), findsNothing);
    await tester.tap(find.text('Повторить подключение'));
    await tester.pump();
    expect(phone.library.joined, 'music');
  });
  test(
      'Existing account uses the local key fragment even from a consumed invitation',
      () {
    expect(mobileLibraryKey(link, gateway), key);
    expect(
        mobileLibraryKey(
            'caveyplayer://invite?u=${Uri.encodeComponent(link)}', gateway),
        key);
    expect(mobileLibraryKey('', gateway, saved: key), key);
    expect(mobileLibraryKey(key.toUpperCase(), gateway), key);
    expect(
        mobileLibraryKey(VpsPairing(gateway, 'c' * 64, key).encode(), gateway),
        key);
  });
  test('Incorrect or incomplete input fails before login', () {
    for (final raw in [
      '',
      '123',
      link.split('#').first,
      'https://drive.google.com/drive/folders/123'
    ]) {
      expect(() => mobileLibraryKey(raw, gateway), throwsFormatException);
    }
    expect(
        () => mobileLibraryKey(
            link, 'https://script.google.com/macros/s/other/exec'),
        throwsFormatException);
  });
}
