import 'config.dart';
import 'core/auth.dart';
import 'core/audio_engine.dart';
import 'core/cloud/gdrive_session.dart';
import 'core/cloud/vps_accounts.dart';
import 'core/cloud/track_heads.dart';
import 'core/cloud/vps_drive.dart';
import 'core/cloud/vps_media_proxy.dart';
import 'mobile/mobile_vps.dart';
import 'dart:async';
import 'dart:io' show File, Platform;
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import 'package:http/http.dart' as http;

import 'core/audio_cache.dart';
import 'core/native_download.dart';
import 'core/drive.dart';
import 'core/connect.dart';
import 'core/jam.dart';
import 'core/library.dart';
import 'mobile/mobile_media.dart';
import 'core/models.dart';
import 'core/log.dart';
import 'core/player.dart';
import 'core/store.dart';
import 'core/covers.dart';
import 'core/dl/service.dart';
import 'core/deezer_mobile_download.dart';
import 'core/lyric_sources.dart';
import 'core/lyrics.dart';
import 'core/preview.dart';
import 'core/social.dart';
import 'core/track_facts.dart';
import 'core/lastfm_sync.dart';
import 'core/wave.dart';
import 'core/web_info.dart';
import 'mobile/mobile_ambient.dart';
import 'mobile/mobile_sleep_timer.dart';
import 'mobile/mobile_auth.dart';
import 'mobile/mobile_home.dart';
import 'mobile/mobile_updater.dart';
import 'mobile/mobile_youtube_service.dart';

/// Все http.Client() приложения на Android — нативные (сетевой стек Android): в Dart защищённое
/// соединение расшифровывается в главном изоляте и тормозит интерфейс (см. NativeHttpClient)
Future<void> main() => NativeDownload.available ? http.runWithClient(_main, NativeHttpClient.new) : _main();

Future<void> _main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  // Шрифты лежат в assets/fonts: без сети и без подмены системным шрифтом, если загрузка не удалась
  GoogleFonts.config.allowRuntimeFetching = false;
  // Во весь экран: прозрачные системные панели, светлые значки
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarContrastEnforced: false,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  await AppLog.init();
  // Ошибки интерфейса — в журнал, а в тестовых сборках ещё и на экран
  FlutterError.onError = (d) {
    FlutterError.presentError(d);
    AppLog.error('Интерфейс', d.exception, d.stack);
    CaveyAndroid.reportUiError(d.exceptionAsString());
  };
  final ambient = MobileAmbient.init();

  try {
    final services = await MobileServices.open();
    await ambient;
    runApp(CaveyAndroid(services: services));
  } catch (e, stack) {
    AppLog.error('Android startup', e, stack);
    runApp(MaterialApp(
      home: Scaffold(
        body: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: SelectableText('Не удалось запустить Cavey Player:\n$e'),
        )),
      ),
    ));
  }
}

class MobileServices {
  final AppStore store;
  final Settings settings;
  final AccountManager accounts;
  final DriveApi drive;
  final LibraryController library;
  final CoverService covers;
  final AudioCache cache;
  final PlayerController player;
  final MobileUpdater updater;
  final LyricsService lyrics;
  final SocialController social;
  final WebInfoService web;
  final PreviewPlayer preview;
  final WaveService wave;
  final MobileYoutubeService youtube;
  final MobileDeezerService deezerDownload;
  final JamController jam;
  late final ConnectController connect;
  late final AppLifecycleListener _connectWake;

  /// Автоматический перенос прослушиваний Spotify из подвязанного Last.fm
  late final LastfmSync lastfm;
  late final MobileSleepTimer sleepTimer = MobileSleepTimer(
    pause: () async {
      if (player.current != null) {
        await player.pause();
        player.onUserAction?.call();
      }
    },
    canPause: () => !jam.active,
  );

  MobileServices._(this.store, this.settings, this.accounts, this.drive,
      this.library, this.covers, this.cache, this.player, this.updater,
      this.lyrics, this.social, this.web, this.preview, this.wave, this.youtube,
      this.deezerDownload, this.jam);

  static Future<MobileServices> open() async {
    final store = await AppStore.open();
    final settings = Settings.fromJson(await store.readJson('settings.json'));
    // Mobile avoids two simultaneous decoders while the UI is in the foreground.
    settings.crossfadeSec = 0;
    // Хранилище Cavey (шлюз на Google Диске или свой сервер): файлы шифруются на устройстве
    selectStorage(settings, kCaveyServer);
    // Older Android profiles could retain the direct Drive flag after migration.
    if (GdriveSession.isGateway(settings.vpsServer)) settings.backend = 'vps';
    GdriveSession.catalogFile = File('${store.sub('catalog').path}${Platform.pathSeparator}files.json');
    VpsDriveApi.heads = TrackHeads(store.sub('heads'), 150 * 1024 * 1024);
    final vpsMode = settings.backend == 'vps';
    final AccountManager accounts = vpsMode
        ? VpsAccountManager(store, settings, AndroidSecrets(), googleIdToken: mobileGoogleIdToken)
        : MobileAccountManager(store, settings);
    await accounts.load();
    final DriveApi drive = vpsMode ? VpsDriveApi.forAccounts(accounts as VpsAccountManager) : DriveApi(accounts);
    final vpsMedia = drive is VpsDriveApi ? VpsMediaProxy(drive) : null;
    final library = LibraryController(store, settings, accounts, drive,
        mobileReadOnlyIndex: true);
    await library.start();
    final covers = CoverService(drive, library, store.sub('covers'), driveSlots: 12, deezerSlots: 4);
    // Картинки из кэша на диске — сразу, до первого экрана
    unawaited(covers.warm(library.allTracks, limit: 300));
    final cache = AudioCache(store.sub('audio'), drive, library, settings);
    await cache.init();
    final player = PlayerController(library, accounts, settings, cache,
        remoteMedia: vpsMedia == null
            ? null
            : (t) async {
                final local = cache.fileFor(t.id);
                if (cache.has(t.id) && local.existsSync()) return EngineMedia(local.path);
                return EngineMedia((await vpsMedia.urlFor(t.id)).toString());
              },
        remotePrefetch: vpsMedia == null ? null : (t) async => cache.has(t.id) ? null : vpsMedia.prefetch(t.id));
    player.restoreSession();
    // Обложки следующих треков очереди качаем заранее, чтобы они уже были, когда дойдёт очередь
    var lastPrefetch = '';
    player.addListener(() {
      final c = player.current;
      if (c == null || c.id == lastPrefetch) return;
      lastPrefetch = c.id;
      final from = player.index + 1;
      final next = <Track>[
        for (final id in player.queue.skip(from).take(5))
          if (library.data.tracks[id] != null) library.data.tracks[id]!,
      ];
      covers.prefetch(next);
    });
    // Уведомление, экран блокировки и кнопки наушников; служба держит приложение живым при игре
    try {
      await CaveyAudioHandler.start(player, library, covers);
    } catch (e, st) {
      AppLog.error('media session', e, st);
    }
    final updater = MobileUpdater()..start();

    // Тексты: сначала ищем рядом с треком на Диске и внутри файла, потом в интернете (как на ПК)
    final lyrics = LyricsService(store.sub('lyrics'));
    lyrics.ownSource = (t) async {
      final email = await library.accessFor(t.source);
      final meta = await drive.getFile(email, t.id, fields: 'id,name,parents');
      final name = '${meta['name'] ?? ''}';
      final dot = name.lastIndexOf('.');
      final base = dot > 0 ? name.substring(0, dot) : name;
      final parents = (meta['parents'] as List?)?.cast<String>() ?? const <String>[];
      if (parents.isNotEmpty && base.isNotEmpty) {
        for (final ext in const ['txt', 'ass', 'lrc']) {
          final found = await drive.listChildren(email, parents.first, nameEquals: '$base.$ext');
          if (found.isEmpty) continue;
          final text = utf8.decode(await drive.download(email, found.first.id), allowMalformed: true);
          if (ext == 'txt' && text.contains('#BPM')) return SourceText(LyricKind.ultrastar, text);
          if (ext == 'ass') return SourceText(LyricKind.ass, text);
          final c = LyricFiles.classify(text);
          if (c != null) return c;
        }
      }
      final head = await drive.readRange(email, t.id, 0, 262143);
      return LyricFiles.embedded(head);
    };
    player.onTrackReady = (t, d) {
      lyrics.forTrack(t, d).then<void>((_) {}, onError: (Object _) {});
      library.noteDuration(t, d);
    };

    // Свой идентификатор устройства: по нему видно, что тот же аккаунт играет на другом устройстве
    var dev = '';
    final saved = await store.readJson('device.json');
    if (saved is Map && '${saved['id']}'.isNotEmpty) dev = '${saved['id']}';
    if (dev.isEmpty) {
      final r = math.Random.secure();
      dev = 'a${List.generate(10, (_) => r.nextInt(36).toRadixString(36)).join()}';
      await store.writeJson('device.json', {'id': dev});
    }
    SocialController.deviceId = dev;
    final social = SocialController(library, drive, player)..start();
    // Джем: слушать вместе с друзьями, как на ПК
    final jam = JamController(library, drive, player, social,
        serverUrl: () => settings.viewOf('ntfy', '1') == '0' ? '' : settings.viewOf('ntfy.server', 'https://ntfy.sh'));
    player.jamActive = () => jam.active;
    social.jamInfo = () => jam.active ? {'id': jam.jamId, 'm': jam.participants, 'h': jam.effectiveHost} : null;
    social.onFreshNotice = jam.onFreshNotice;
    jam.start();
    player.onUserAction = social.onUserAction;
    final web = WebInfoService(store.sub('web'), library);
    TrackFacts(store, web.recording).attach(social);
    final lastfm = LastfmSync(
      dir: store.sub('lastfm'),
      user: () => settings.viewOf('lastfm.user', ''),
      cursor: () => int.tryParse(settings.viewOf('lastfm.cursor', '0')) ?? 0,
      saveCursor: (v) async {
        settings.view['lastfm.cursor'] = '$v';
        await library.saveSettings();
      },
    );
    final preview = PreviewPlayer(player);
    // Скачивание новых треков из интернета делает программа на ПК; на телефоне её нет,
    // поэтому «Моя волна» здесь работает только по готовой библиотеке
    final downloads = DownloadService(library, store.sub('downloads'), cache: cache, covers: covers);
    final wave = await WaveService.open(store, library, player, social, web, downloads);
    wave.discover = false;
    final youtube = MobileYoutubeService(library);
    await youtube.load();
    // Скачивание полного аудио из Deezer по ARL-куке: очередь, нативный HTTP, загрузка в библиотеку
    final deezerDownload = MobileDeezerService(library, store.sub('downloads'));
    await deezerDownload.ready;
    final services = MobileServices._(
        store, settings, accounts, drive, library, covers, cache, player, updater,
        lyrics, social, web, preview, wave, youtube, deezerDownload, jam);
    var phone = 'Телефон';
    try {
      phone = await const MethodChannel('cavey/output').invokeMethod<String>('model') ?? phone;
    } catch (_) {}
    // Управление с другого своего устройства, как в Spotify
    final connect = services.connect = ConnectController(
      player: player,
      deviceId: dev,
      deviceName: phone,
      kind: 'phone',
      send: jam.sendDevice,
      account: () => library.me,
      clock: () => jam.serverNow,
      busy: () => jam.active,
      notify: library.messages.add,
      libraryIds: () => library.data.tracks.keys,
    );
    jam.onDevice = connect.onMessage;
    jam.addListener(() {
      if (jam.active) connect.release();
    });
    connect.start();
    unawaited(connect.discover());
    // Пока телефон спал, музыку могли переключить на другом устройстве
    DateTime? hiddenAt;
    services._connectWake = AppLifecycleListener(
      onHide: () => hiddenAt = DateTime.now(),
      onResume: () {
        final at = hiddenAt;
        hiddenAt = null;
        if (at != null && DateTime.now().difference(at) > const Duration(minutes: 1)) unawaited(connect.discover());
      },
    );
    services.lastfm = lastfm..start();
    return services;
  }
}
