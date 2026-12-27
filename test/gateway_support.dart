// Общее для тестов хранилища. CAVEY_GATEWAY=1 — каждый файл тестов поднимает свой шлюз
// (настоящий tools/gateway/Code.gs на имитации Google); CAVEY_TEST_SERVER — готовый сервер Cavey.
import 'dart:convert';
import 'dart:io';

import 'package:cave_player/core/cloud/gdrive_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

const testLogin = 'e2e';
const testPassword = 'e2e-only-long-password';

String? testServer(int port) => Platform.environment['CAVEY_GATEWAY'] == '1'
    ? 'http://127.0.0.1:$port/gateway'
    : Platform.environment['CAVEY_TEST_SERVER'];

Future<Map> gatewayTest(String server, Map body) async =>
    jsonDecode(utf8.decode((await http.post(Uri.parse(server).replace(path: '/test'), body: jsonEncode(body))).bodyBytes)) as Map;

/// Поиск Google отстаёт на секунды: столько ждём, пока новый файл увидят другие
Future<void> indexed() => Future<void>.delayed(const Duration(milliseconds: 1100));

/// Вызывать из setUpAll. Против обычного сервера Cavey ничего не делает
Future<void> prepareGateway(String? server, String password) async {
  if (server == null || !GdriveSession.isGateway(server)) return;
  final node = await Process.start('node', ['tools/gateway/mock.mjs', '${Uri.parse(server).port}']);
  addTearDown(node.kill);
  node.stderr.transform(utf8.decoder).listen(stderr.write);
  await node.stdout.transform(utf8.decoder).firstWhere((s) => s.contains('ready')).timeout(const Duration(seconds: 15));
  GdriveSession.driveBase = Uri.parse(server).replace(path: '/drive/v3');
  for (final (name, role) in [('e2e', 'owner'), ('friend', 'member')]) {
    await gatewayTest(server, {
      'run': "saveUser_({id:'id-$name',username:'$name',email:'$name@example.com',name:'',role:'$role',pw:pwHash_('id-$name',__a[0])})",
      'args': [await passwordProof(name, password)],
    });
  }
}
