import 'dart:convert';
import 'package:cave_player/core/vps/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('local email or username authentication and one refresh retry', () async {
    var refresh = 0;
    var login = 0;
    final client = MockClient((req) async {
      final path = req.url.path;
      if (path == '/v1/auth/login') {
        login++;
        expect(jsonDecode(req.body)['identifier'], 'friend@example.net');
        return http.Response('{"accessToken":"old","refreshToken":"r","user":{"id":"a"}}', 200);
      }
      if (path == '/v1/auth/refresh') {
        refresh++;
        return http.Response('{"accessToken":"new","refreshToken":"r2","user":{"id":"a"}}', 200);
      }
      if (req.headers['authorization'] == 'Bearer old') return http.Response('{}', 401);
      expect(req.headers['authorization'], 'Bearer new');
      return http.Response('{"revision":1,"snapshot":{}}', 200);
    });
    final api = CaveyVpsApi(Uri.parse('https://cavey.example.net'), client: client);
    await api.login('friend@example.net', 'password');
    expect((await api.library())['revision'], 1);
    expect(login, 1);
    expect(refresh, 1);
    api.dispose();
  });
  test('rejects cleartext and non-origin URLs', () {
    expect(() => CaveyVpsApi(Uri.parse('http://cavey.example.net')), throwsArgumentError);
    expect(() => CaveyVpsApi(Uri.parse('https://cavey.example.net/path')), throwsArgumentError);
  });
}
