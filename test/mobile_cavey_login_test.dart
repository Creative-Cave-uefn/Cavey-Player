import 'package:cave_player/core/cloud/vps_session.dart';
import 'package:cave_player/mobile/mobile_invites.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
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
  group('Mobile invitation management', _invitationTests);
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

class _InviteSession extends Fake implements VpsSession {
  _InviteSession(String role) : user = VpsUser('id', 'tester', '', 'Tester', role);
  @override
  VpsUser user;
}

class _InviteAccounts extends Fake implements VpsAccountManager {
  _InviteAccounts(String role) : session = _InviteSession(role);

  @override
  final VpsSession session;
  @override
  bool get ready => true;
  @override
  bool signedOut = false;
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  void addListener(VoidCallback listener) => _notifier.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _notifier.removeListener(listener);

  final items = <VpsInviteInfo>[];
  int lists = 0;
  bool failList = false;
  bool failRevoke = false;
  ({int uses, int days, String? email})? created;
  String? revoked;
  final link = VpsInvite('https://script.google.com/macros/s/test/exec', 'b' * 64, 'a' * 64);

  @override
  Future<List<VpsInviteInfo>> listInvites() async {
    lists++;
    if (failList) throw DriveException(503, 'offline', offline: true);
    return List.of(items);
  }

  @override
  Future<VpsInvite> createInvite({int uses = 20, int days = 14, String? email}) async {
    created = (uses: uses, days: days, email: email);
    items.add(VpsInviteInfo('new-id', uses, DateTime.now().add(Duration(days: days)), email ?? ''));
    return link;
  }

  @override
  Future<void> revokeInvite(String id) async {
    if (failRevoke) throw DriveException(403, 'forbidden');
    revoked = id;
    items.removeWhere((i) => i.id == id);
  }
}

Future<void> _openInvites(WidgetTester tester, _InviteAccounts accounts) async {
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(body: SingleChildScrollView(child: MobileInvitesPanel(accounts: accounts))),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

// Fixed frames rather than pumpAndSettle: a progress indicator deliberately
// remains active behind the modal while creating or revoking an invitation.
Future<void> _inviteTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}


void _invitationTests() {
  test('Invitation management is restricted to signed-in administrators', () {
    for (final role in ['owner', 'admin', 'member']) {
      final a = _InviteAccounts(role);
      expect(canManageMobileInvites(a), role != 'member');
      a.signedOut = true;
      expect(canManageMobileInvites(a), isFalse);
    }
  });

  testWidgets('Regular members cannot manage invitations or fetch them', (tester) async {
    final a = _InviteAccounts('member');
    await _openInvites(tester, a);
    expect(find.text('Создать приглашение'), findsNothing);
    expect(a.lists, 0);
  });

  testWidgets('Creation validates options, presents QR and copies the full link', (tester) async {
    final a = _InviteAccounts('admin');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _openInvites(tester, a);
    expect(find.text('Нет действующих приглашений'), findsOneWidget);
    await tester.tap(find.text('Создать приглашение'));
    await _inviteTransition(tester);
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(3));
    await tester.enterText(fields.at(0), '0');
    await tester.tap(find.text('Создать'));
    await _inviteTransition(tester);
    expect(find.text('Укажите число от 1 до 200'), findsOneWidget);
    expect(a.created, isNull);
    await tester.enterText(fields.at(0), '3');
    await tester.enterText(fields.at(1), '5');
    await tester.ensureVisible(fields.at(2));
    await tester.enterText(fields.at(2), 'Friend@example.com');
    await tester.tap(find.text('Создать'));
    await _inviteTransition(tester);
    expect(a.created, (uses: 3, days: 5, email: 'friend@example.com'));
    expect(find.byType(QrImageView), findsOneWidget);
    final copy = find.text('Скопировать ссылку');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await _inviteTransition(tester);
    expect(copied, a.link.link);
    await tester.tap(find.text('Готово'));
    await _inviteTransition(tester);
    expect(find.text('Действующие: 1'), findsOneWidget);
    expect(find.text('friend@example.com'), findsOneWidget);
    expect(find.textContaining('Осталось использований: 3'), findsOneWidget);
  });

  testWidgets('A failed list can be retried; expired entries are omitted', (tester) async {
    final a = _InviteAccounts('owner')..failList = true;
    final now = DateTime.now();
    a.items.addAll([
      VpsInviteInfo('active-id', 7, now.add(const Duration(days: 2)), ''),
      VpsInviteInfo('expired-id', 2, now.subtract(const Duration(days: 1)), ''),
      VpsInviteInfo('spent-id', 0, now.add(const Duration(days: 1)), ''),
    ]);
    await _openInvites(tester, a);
    expect(find.textContaining('Не удалось загрузить список'), findsOneWidget);
    a.failList = false;
    await tester.tap(find.text('Обновить'));
    await _inviteTransition(tester);
    expect(find.text('Действующие: 1'), findsOneWidget);
    expect(find.textContaining('active-id'), findsOneWidget);
    expect(find.textContaining('spent-id'), findsOneWidget);
    expect(find.textContaining('expired-id'), findsNothing);
  });

  testWidgets('Revocation can be cancelled, retried and removes only the chosen invitation', (tester) async {
    final a = _InviteAccounts('owner');
    final now = DateTime.now();
    a.items.addAll([
      VpsInviteInfo('a-id', 2, now.add(const Duration(days: 3)), 'a@example.com'),
      VpsInviteInfo('b-id', 5, now.add(const Duration(days: 1)), 'b@example.com'),
    ]);
    await _openInvites(tester, a);
    final first = find.descendant(
      of: find.byKey(const ValueKey('a-id')),
      matching: find.byTooltip('Отозвать приглашение'),
    );
    await tester.tap(first);
    await _inviteTransition(tester);
    expect(find.text('Отозвать приглашение?'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await _inviteTransition(tester);
    expect(a.revoked, isNull);
    a.failRevoke = true;
    await tester.tap(first);
    await _inviteTransition(tester);
    await tester.tap(find.text('Отозвать'));
    await _inviteTransition(tester);
    expect(find.textContaining('Не удалось отозвать приглашение'), findsOneWidget);
    expect(find.text('a@example.com'), findsOneWidget);
    a.failRevoke = false;
    await tester.ensureVisible(first);
    await tester.tap(first);
    await _inviteTransition(tester);
    await tester.tap(find.text('Отозвать'));
    await _inviteTransition(tester);
    expect(a.revoked, 'a-id');
    expect(find.text('a@example.com'), findsNothing);
    expect(find.text('b@example.com'), findsOneWidget);
  });
}
