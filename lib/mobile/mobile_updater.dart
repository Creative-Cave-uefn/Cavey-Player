import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';

import '../config.dart';
import '../core/log.dart';
import '../core/updater.dart' show Updater;

/// Свежая сборка для телефона.
class MobileBuild {
  final String version;
  final String notes;
  final String url;
  final int size;
  final String? sha256;
  final String branch;
  bool get isTest => branch.isNotEmpty;
  const MobileBuild({
    required this.version,
    required this.notes,
    required this.url,
    required this.size,
    this.sha256,
    this.branch = '',
  });
}

/// Автообновление Android-версии. Сборки лежат рядом с Windows-версиями, в cave-player-releases,
/// но с тегами `android-v<версия>` и как пререлиз — Windows-плеер их не видит.
/// Ставить обновление поверх можно, пока подпись APK та же (в CI она всегда одна).
class MobileUpdater extends ChangeNotifier {
  static const _channel = MethodChannel('cavey/installer');
  static final _tag = RegExp(r'^android-v(\d+(?:\.\d+)*)$');
  static final _testTag = RegExp(r'^android-test-([a-z0-9-]+)-v(\d+(?:\.\d+)*)$');
  static const _asset = 'CaveyPlayer.apk';
  static const _testRepo = 'Creative-Cave-uefn/Cavey-Player';
  static const _stableRepo = 'Creative-Cave-uefn/Cavey-Player-Releases';

  bool get enabled => kAppVersion.isNotEmpty && Platform.isAndroid;
  String get channel => kBuildChannel.startsWith('mobile/') ? kBuildChannel : '';
  bool canInstall(MobileBuild build) => enabled && isUpgrade(build, kAppVersion);

  MobileBuild? available;
  List<MobileBuild> testBuilds = const [];
  MobileBuild? stableBuild;
  bool loadingTestBuilds = false;
  String? testError;
  bool checking = false;
  bool upToDate = false;
  double? progress;
  String? error;
  DateTime? checkedAt;
  Timer? _timer;

  void start() {
    if (!enabled) return;
    unawaited(check());
    _timer = Timer.periodic(const Duration(hours: 4), (_) => check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static bool isUpgrade(MobileBuild build, String installedVersion) =>
      Updater.isNewer(build.version, installedVersion);

  @visibleForTesting
  static List<MobileBuild> buildsFrom(List<dynamic> releases, {required bool tests}) {
    final latest = <String, MobileBuild>{};
    for (final r in releases.whereType<Map>()) {
      if (r['draft'] == true) continue;
      final tag = '${r['tag_name']}';
      final m = (tests ? _testTag : _tag).firstMatch(tag);
      if (m == null) continue;
      final v = m.group(tests ? 2 : 1)!;
      var branch = '';
      if (tests) {
        if (r['prerelease'] != true) continue;
        final name = '${r['name']}';
        final prefix = 'Android тест $v (';
        if (!name.startsWith(prefix) || !name.endsWith(')')) continue;
        branch = name.substring(prefix.length, name.length - 1);
        if (!branch.startsWith('mobile/') || Updater.slugOf(branch) != m.group(1)) continue;
      }
      final asset = (r['assets'] as List? ?? const [])
          .whereType<Map>()
          .where((a) => a['name'] == _asset && a['state'] == 'uploaded')
          .firstOrNull;
      if (asset == null) continue;
      final url = '${asset['browser_download_url'] ?? ''}';
      if (Uri.tryParse(url)?.scheme != 'https') continue;
      final previous = latest[branch];
      if (previous != null && !Updater.isNewer(v, previous.version)) continue;
      final digest = '${asset['digest'] ?? ''}';
      latest[branch] = MobileBuild(
        version: v, branch: branch, notes: _cleanNotes('${r['body'] ?? ''}'),
        url: url, size: (asset['size'] as num?)?.toInt() ?? 0,
        sha256: digest.startsWith('sha256:') ? digest.substring(7) : null,
      );
    }
    return latest.values.toList()
      ..sort((a, b) => Updater.isNewer(a.version, b.version) ? -1 :
          Updater.isNewer(b.version, a.version) ? 1 : a.branch.compareTo(b.branch));
  }

  @visibleForTesting
  static MobileBuild? buildForChannel(List<MobileBuild> builds, String channel) =>
      builds.where((b) => b.branch == channel).firstOrNull;

  Future<List<MobileBuild>> _fetchBuilds({required bool tests}) async {
    final client = http.Client();
    try {
      final repo = tests ? _testRepo : _stableRepo;
      final releases = <dynamic>[];
      for (var page = 1; page <= 5; page++) {
        final res = await client.get(
          Uri.parse('https://api.github.com/repos/$repo/releases?per_page=100&page=$page'),
          headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'CaveyAndroid/$kAppVersion'},
        ).timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) throw 'GitHub ответил ${res.statusCode}';
        final items = jsonDecode(res.body) as List;
        releases.addAll(items);
        if (items.length < 100) break;
      }
      return buildsFrom(releases, tests: tests);
    } finally {
      client.close();
    }
  }

  Future<void> loadTestBuilds() async {
    if (!enabled || loadingTestBuilds) return;
    loadingTestBuilds = true;
    testError = null;
    notifyListeners();
    try {
      final builds = await Future.wait([
        _fetchBuilds(tests: true),
        _fetchBuilds(tests: false),
      ]);
      testBuilds = builds[0];
      stableBuild = buildForChannel(builds[1], '');
    } catch (e) {
      AppLog.info('Тестовые сборки Android: $e');
      testError = 'Не удалось загрузить список сборок';
    } finally {
      loadingTestBuilds = false;
      notifyListeners();
    }
  }

  Future<void> check({bool manual = false}) async {
    if (!enabled || checking || progress != null) return;
    checking = true;
    error = null;
    if (manual) notifyListeners();
    try {
      final builds = await _fetchBuilds(tests: channel.isNotEmpty);
      final best = buildForChannel(builds, channel);
      checkedAt = DateTime.now();
      if (best != null && canInstall(best)) {
        available = best;
        upToDate = false;
        AppLog.info('Обновления Android: доступна ${best.version}, у меня $kAppVersion');
      } else {
        available = null;
        upToDate = best != null;
        if (best == null && manual) error = 'Для текущего канала нет опубликованных сборок';
      }
    } catch (e) {
      AppLog.info('Обновления Android: проверка не удалась: $e');
      if (manual) error = 'Не удалось проверить обновления';
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  static String _cleanNotes(String s) {
    final skip = RegExp(r'^\s*(Co-Authored-By:|Claude-Session:|Signed-off-by:)', caseSensitive: false);
    return s.split('\n').where((l) => !skip.hasMatch(l)).join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  /// Скачивает APK и открывает системный установщик. Возвращает false, если нужно разрешение:
  /// тогда открывается экран настроек «Установка неизвестных приложений».
  Future<bool> install({MobileBuild? selected}) async {
    final build = selected ?? available;
    if (build == null || !canInstall(build) || progress != null) return false;
    error = null;
    progress = 0;
    notifyListeners();
    // Обычный потоковый клиент Dart: нативный (см. NativeHttpClient) отдаёт тело целиком,
    // а установщик весит ~100 МБ и показывает ход скачивания
    final client = IOClient();
    try {
      if (await _channel.invokeMethod<bool>('canInstall') != true) {
        await _channel.invokeMethod<void>('openSettings');
        return false;
      }
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      final part = File('${dir.path}/$_asset.part');
      final req = http.Request('GET', Uri.parse(build.url))..headers['User-Agent'] = 'CaveyAndroid/$kAppVersion';
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'Сервер ответил ${res.statusCode}';
      final total = res.contentLength ?? build.size;
      final sink = part.openWrite();
      var got = 0;
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) {
          final p = got / total;
          if (p - (progress ?? 0) >= 0.01) {
            progress = p.clamp(0.0, 1.0);
            notifyListeners();
          }
        }
      }
      await sink.close();
      if (build.size > 0 && got != build.size) throw 'Файл скачался не полностью';
      if (build.sha256 != null) {
        final sum = (await crypto.sha256.bind(part.openRead()).first).toString();
        if (sum.toLowerCase() != build.sha256!.toLowerCase()) throw 'Контрольная сумма не совпала';
      }
      final apk = await part.rename('${dir.path}/$_asset');
      await _channel.invokeMethod<bool>('install', {'path': apk.path});
      return true;
    } catch (e) {
      AppLog.info('Обновления Android: установка не удалась: $e');
      error = 'Не удалось скачать обновление: $e';
      return false;
    } finally {
      client.close();
      progress = null;
      notifyListeners();
    }
  }
}
