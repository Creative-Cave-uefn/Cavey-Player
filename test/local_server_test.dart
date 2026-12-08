import 'package:flutter_test/flutter_test.dart';
import 'package:cave_player/config.dart';
import 'package:cave_player/core/drive.dart';
void main() {
  tearDown(() {
    localServerMode = false;
    localServerToken = 'local';
  });
  test('desktop server routes metadata, media and writes to the configured PC', () {
    configureLocalServer('http://192.168.1.10:8765', 'poc-token');
    expect(DriveApi.api('files').toString(), 'http://192.168.1.10:8765/api/files');
    expect(DriveApi.mediaUrl('local_id_test').host, '192.168.1.10');
    expect(DriveApi.mediaUrl('local_id_test').queryParameters['alt'], 'media');
    expect(DriveApi.upload('files/local_id_test').path, '/api/write/files/local_id_test');
    expect(parseDriveId('local_root'), 'local_root');
    expect(parseDriveId('https://drive.google.com/drive/folders/123456789012'), isNull);
  });
}
