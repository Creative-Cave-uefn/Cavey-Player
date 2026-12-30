import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'config.dart';
import 'core/audio_engine.dart';
import 'core/cloud/gdrive_session.dart';
import 'core/cloud/vps_accounts.dart';
import 'core/cloud/track_heads.dart';
import 'core/cloud/vps_drive.dart';
import 'core/cloud/vps_media_proxy.dart';
import 'core/preview.dart';
import 'core/web_info.dart';
import 'core/album_order.dart';
import 'core/karaoke.dart';
import 'core/wave.dart';
import 'core/app_icon.dart';
import 'core/audio_cache.dart';
import 'core/automix.dart';
import 'core/auth.dart';
import 'core/covers.dart';
import 'core/discord.dart';
import 'core/device_export.dart';
import 'core/migration.dart';
import 'core/dl/service.dart';
import 'core/dl/tools.dart';
import 'core/drive.dart';
import 'core/connect.dart';
import 'core/jam.dart';
import 'core/library.dart';
import 'core/lyric_sources.dart';
import 'core/perf.dart';
import 'core/track_facts.dart';
import 'core/lastfm_sync.dart';
import 'core/log.dart';
import 'core/lyrics.dart';
import 'core/player.dart';
import 'core/social.dart';
import 'core/store.dart';
import 'core/single_instance.dart';
import 'core/taskbar.dart';
import 'core/autostart.dart';
import 'core/notify_prefs.dart';
import 'core/tray.dart';
import 'core/tray_cleanup.dart';
import 'core/visibility.dart';
import 'core/media_keys.dart';
import 'core/share_link.dart';
import 'core/updater.dart';
import 'ui/ambient.dart';
import 'ui/capped_ticker.dart' show HiddenFreeze;
import 'ui/onboarding.dart';
import 'ui/prism.dart' show themeAccent;
import 'ui/window_bar.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';
import 'ui/tray_dialog.dart';

/// Нужен, чтобы показать окно вопроса, когда окна самого приложения в дереве ещё нет под рукой
final navigatorKey = GlobalKey<NavigatorState>();

class AppServices {
  final AppStore store;
  final Settings settings;
  final AccountManager accounts;
  final DriveApi drive;
  final LibraryController lib;
  final PlayerController player;
  final CoverService covers;
  final Updater updater;
  final AudioCache cache;
  final LyricsService lyrics;
  final SocialController social;
  final JamController jam;
  late final ConnectController connect;
  final DiscordPresence discord;
  final DownloadService downloads;
  final TrayController tray;

  /// Фото, описания и новинки исполнителей из интернета, отрывки треков
  late final WebInfoService web;
  late final PreviewPlayer preview;
  late final WaveService wave;
  late final KaraokeService karaoke;

  /// «Скачать на устройство»: треки, альбомы и плейлисты обычными файлами в выбранную папку
  late final DeviceExport exporter;

  /// Перенос старых треков с дисков друзей на диск владельца подписки
  late final LibraryMigration migration;
  late final MediaKeys mediaKeys;

  /// Автоматический перенос прослушиваний Spotify из подвязанного Last.fm
  late final LastfmSync lastfm;
  late final TaskbarController taskbar;

  /// Ссылка caveplayer://track/…, пришедшая при запуске или от второй копии; окно её обрабатывает и очищает
  final ValueNotifier<String?> incomingLink = ValueNotifier(null);

  /// Ключи Google вшиты при сборке — тогда друзьям не нужно ничего вводить
  final bool keysBuiltIn;

  AppServices._(this.store, this.settings, this.accounts, this.drive, this.lib, this.player, this.covers, this.updater, this.cache, this.lyrics, this.social, this.jam, this.discord, this.downloads, this.tray, this.keysBuiltIn);

  static Future<AppServices> create() async {
    final store = await AppStore.open();
    final updater = Updater(store);
    // Скачанное в прошлый раз обновление ставим до запуска интерфейса
    if (await updater.installPendingOnStart()) exit(0);
    final settings = Settings.fromJson(await store.readJson('settings.json'));
    // Свой акцент, если выбран; иначе — акцент темы («Призма») или фирменный жёлтый
    C.setAccent(themeAccent(settings));
    final builtIn = kGoogleClientId.isNotEmpty && kGoogleClientSecret.isNotEmpty;
    if (builtIn) {
      settings
        ..clientId = kGoogleClientId
        ..clientSecret = kGoogleClientSecret;
    }
    // Хранилище Cavey (шлюз на Google Диске или свой сервер): файлы шифруются на устройстве
    selectStorage(settings, kCaveyServer);
    GdriveSession.catalogFile = File('${store.sub('catalog').path}${Platform.pathSeparator}files.json');
    VpsDriveApi.heads = TrackHeads(store.sub('heads'), 500 * 1024 * 1024);
    final vpsMode = settings.backend == 'vps';
    final AccountManager accounts =
        vpsMode ? VpsAccountManager(store, settings, SecretStore.platform(store.sub('secrets'))) : AccountManager(store, settings);
    await accounts.load();
    final DriveApi drive = vpsMode ? VpsDriveApi.forAccounts(accounts as VpsAccountManager) : DriveApi(accounts);
    final vpsMedia = drive is VpsDriveApi ? VpsMediaProxy(drive) : null;
    final lib = LibraryController(store, settings, accounts, drive);
    final covers = CoverService(drive, lib, store.sub('covers'));
    final cache = AudioCache(store.sub('audio'), drive, lib, settings);
    final player = PlayerController(lib, accounts, settings, cache,
        remoteMedia: vpsMedia == null
            ? null
            : (t) async {
                // Сохранённый на компьютере трек играет с диска; остальные — через расшифровывающий прокси
                final local = cache.fileFor(t.id);
                if (cache.has(t.id) && local.existsSync()) return EngineMedia(local.path);
                return EngineMedia((await vpsMedia.urlFor(t.id)).toString());
              },
        remotePrefetch: vpsMedia == null ? null : (t) async => cache.has(t.id) ? null : vpsMedia.prefetch(t.id));
    final lyrics = LyricsService(store.sub('lyrics'));
    // Текст ищем сразу, как трек открылся: панель потом покажет его без ожидания
    // Л1, Л6: сначала смотрим, нет ли текста рядом с треком на Диске или внутри самого файла
    lyrics.ownSource = (t) async {
      final email = await lib.accessFor(t.source);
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
      lib.noteDuration(t, d);
      // Л5: текст следующего трека ищем заранее, вместе с предзагрузкой звука
      final next = player.upcoming.firstOrNull;
      if (next != null && (next.durationMs ?? 0) > 0 && !lyrics.known(next)) {
        lyrics.forTrack(next, Duration(milliseconds: next.durationMs!)).then<void>((_) {}, onError: (Object _) {});
      }
    };
    PerfLog.start(); // И1: раз в минуту в журнал — кадры и время отрисовки
    accounts.addListener(lib.saveSettings);
    await lib.start();
    if (drive is VpsDriveApi) {
      // Любимое, плейлисты и новинки начинаем качать, когда запуск уже позади
      Timer(const Duration(seconds: 25), () {
        final fresh = lib.allTracks.toList()..sort((a, b) => b.added.compareTo(a.added));
        final ids = {
          for (final t in lib.liked) t.id,
          for (final p in lib.data.playlists) ...lib.playlistTracks(p.id).map((t) => t.id),
          for (final t in fresh) t.id,
        };
        unawaited(drive.fillHeads([for (final id in ids) if (!cache.has(id)) id]));
      });
    }
    // Картинки первых треков читаем с диска заранее, чтобы список открылся уже с обложками
    unawaited(covers.warm(lib.allTracks));
    updater.start();
    await cache.init();
    player.restoreSession();
    // Постоянный ключ этой установки в учёте прослушиваний: прослушивания с ПК и телефона складываются
    var statsDev = '';
    final savedDev = await store.readJson('device.json');
    if (savedDev is Map && '${savedDev['id']}'.isNotEmpty) statsDev = '${savedDev['id']}';
    if (statsDev.isEmpty) {
      final r = math.Random.secure();
      statsDev = 'p${List.generate(10, (_) => r.nextInt(36).toRadixString(36)).join()}';
      await store.writeJson('device.json', {'id': statsDev});
    }
    SocialController.statsDevice = statsDev;
    final social = SocialController(lib, drive, player)..start();
    final discord = DiscordPresence();
    void showInDiscord() => discord.update(
          player.current,
          playing: player.playing,
          position: player.position.value,
          duration: player.duration,
          enabled: settings.discord,
        );
    player.addListener(showInDiscord);
    // Слушаем вместе с другом: переходы идут по его трекам, плавный переход мешал бы синхронизации
    final jam = JamController(lib, drive, player, social,
        serverUrl: () => settings.viewOf('ntfy', '1') == '0' ? '' : settings.viewOf('ntfy.server', 'https://ntfy.sh'));
    player.jamActive = () => jam.active;
    social.jamInfo = () => jam.active ? {'id': jam.jamId, 'm': jam.participants, 'h': jam.effectiveHost} : null;
    social.onFreshNotice = jam.onFreshNotice;
    jam.start();
    player.onUserAction = () {
      social.onUserAction();
      showInDiscord();
    };
    final downloads = DownloadService(lib, store.sub('downloads'), cache: cache, covers: covers,
        onAudioReplaced: (id) {
      player.invalidateStream(id);
      vpsMedia?.invalidate(id);
    });
    unawaited(downloads.restore());
    late final AppServices app;
    final tray = TrayController(
      player: player,
      settings: settings,
      save: lib.saveSettings,
      onQuit: () => app.shutdown(),
      askFirstTime: () async {
        final context = navigatorKey.currentContext;
        if (context == null) return true;
        return askTrayOnClose(context);
      },
    );
    app = AppServices._(
        store, settings, accounts, drive, lib, player, covers, updater, cache, lyrics, social, jam, discord, downloads, tray, builtIn);
    app.connect = ConnectController(
      player: player,
      deviceId: statsDev,
      deviceName: computerName,
      kind: 'pc',
      send: jam.sendDevice,
      account: () => lib.me,
      clock: () => jam.serverNow,
      busy: () => jam.active,
      notify: lib.messages.add,
      libraryIds: () => lib.data.tracks.keys,
    );
    jam.onDevice = app.connect.onMessage;
    jam.addListener(() {
      if (jam.active) app.connect.release();
    });
    app.connect.start();
    unawaited(app.connect.discover());
    unawaited(AudioOutputs.select(settings.viewOf('audio.output', 'auto')));
    app.exporter = DeviceExport(lib, drive, cache, Tools(store.sub('tools')));
    app.migration = LibraryMigration(lib, store);
    app.web = WebInfoService(store.sub('web'), lib);
    TrackFacts(store, app.web.recording).attach(social);
    app.lastfm = LastfmSync(
      dir: store.sub('lastfm'),
      user: () => settings.viewOf('lastfm.user', ''),
      cursor: () => int.tryParse(settings.viewOf('lastfm.cursor', '0')) ?? 0,
      saveCursor: (v) async {
        settings.view['lastfm.cursor'] = '$v';
        await lib.saveSettings();
      },
    )..start();
    // Докачали альбом из Deezer — ставим треки в порядок Deezer (с задержкой: часть файлов ещё может грузиться на Диск)
    downloads.onJobDone = (job) {
      final title = (job.intoAlbum ?? '').trim();
      if (title.isEmpty) return;
      Future<void>.delayed(const Duration(seconds: 12), () async {
        try {
          final want = job.intoAlbumArtist?.trim().toLowerCase() ?? '';
          final found = lib.albums.where((a) => a.title.toLowerCase() == title.toLowerCase());
          final a = found.where((x) => want.isEmpty || x.artist.toLowerCase() == want).firstOrNull ?? found.firstOrNull;
          if (a != null) await sortAlbumByDeezer(lib, app.web, a);
        } catch (e) {
          AppLog.warn('Порядок альбома по Deezer не выставился', e);
        }
      });
    };
    app.preview = PreviewPlayer(player);
    app.karaoke = KaraokeService(store.sub('karaoke'), lib, drive, cache, Tools(store.sub('tools')));
    // Умный переход: профили звука треков и темп из Deezer (если уже узнали)
    player.mixer = MixAnalyzer(store.sub('mix'), cache, Tools(store.sub('tools')))..onProfile = (id) {
        if (id == player.current?.id) player.refreshNormalize();
      };
    final tempo = <String, double?>{};
    player.tempoOf = (t) {
      if (tempo.containsKey(t.id)) return tempo[t.id];
      tempo[t.id] = null;
      if (t.artists.isNotEmpty) app.web.bpm(t.artists.first, t.title).then((b) => tempo[t.id] = b).catchError((Object _) => null);
      return null;
    };
    app.wave = await WaveService.open(store, lib, player, social, app.web, downloads);
    Updater.beforeExit = () async {
      await social.flushLocal();
      await tray.dispose();
    };
    app.mediaKeys = MediaKeys(player, settings)..start();
    unawaited(tray.start());
    // Автозапуск: заново записываем команду, если программу переустановили в другую папку
    if (settings.autostartMode != 'off') unawaited(Autostart.apply(settings.autostartMode));
    // Значок в цвете акцента: в трее и у окна — сразу при запуске
    unawaited(app.collectIconResult().then((_) => app.refreshAppIcon()));
    // Значки, оставшиеся от закрытых принудительно прошлых версий, Проводник выбрасывает, когда над ними «проведут курсор»
    Timer(const Duration(seconds: 2), sweepGhostTrayIcons);
    Timer(const Duration(seconds: 12), sweepGhostTrayIcons);
    // Ярлык на панели задач запускает вторую копию; она просит первую показать окно
    listenForSecondLaunch(() {
      unawaited(tray.showWindow());
      final link = takePendingLink();
      if (link != null) app.incomingLink.value = link;
    });
    // Кнопки «Назад / Пауза / Дальше» в превью на панели задач живут до выхода из приложения
    app.taskbar = TaskbarController(player);
    unawaited(app.taskbar.start());
    return app;
  }

  // ---------- значок в цвете акцента ----------

  String _accentHex() => C.accentHex(C.accent);

  /// Какой значок должен быть в файле программы: цвет и версия (после обновления файл новый, со стандартным значком)
  String _wantedExeIcon() => '${_accentHex()}@$kAppVersion';

  /// Значок файла программы ещё не в цвете акцента (сменили цвет или обновились)
  bool get exeIconPending {
    final applied = settings.viewOf('exeIcon', '');
    final isDefault = C.accent.value == C.defaultAccent.value;
    // Стандартный цвет и значок ни разу не меняли — менять нечего
    if (applied.isEmpty && isDefault) return false;
    return applied != _wantedExeIcon();
  }

  /// Сколько раз подряд замена значка в файле программы не удалась (после двух неудач сама на выходе не запускается)
  int get exeIconFails => int.tryParse(settings.viewOf('exeIconFails', '0')) ?? 0;

  String get _iconResultPath => '${store.dir.path}${Platform.pathSeparator}icon-result.txt';

  /// Итог прошлой замены значка файла: скрипт кладёт его, когда приложение уже закрыто.
  /// Значок считаем сменённым только если замена действительно прошла
  Future<void> collectIconResult() async {
    final r = await AppIcon.takeResult(_iconResultPath);
    if (r == null) return;
    if (r.$1) {
      settings.view['exeIcon'] = r.$2;
      settings.view.remove('exeIconFails');
      AppLog.info('Значок файла программы заменён (${r.$2})');
    } else {
      settings.view['exeIconFails'] = '${exeIconFails + 1}';
      AppLog.warn('Значок файла программы не заменился', r.$2);
    }
    await lib.saveSettings();
  }

  /// Значок в трее и у окна — в цвет акцента (или стандартный)
  Future<void> refreshAppIcon() async {
    try {
      final isDefault = C.accent.value == C.defaultAccent.value;
      final path = await AppIcon.prepare(store.dir, C.accent.value, isDefault: isDefault) ?? AppIcon.defaultIcon;
      AppLog.info('Значок акцента: $path');
      await tray.setIcon(path);
      final changed = !isDefault || settings.viewOf('exeIcon', '').isNotEmpty;
      await AppIcon.applyToWindow(path);
      // Ярлыки (панель задач, «Пуск», рабочий стол) получают значок сразу, без перезапуска
      // (повторно — только после смены цвета или обновления: установщик пересоздаёт ярлыки со стандартным значком)
      final lnkWant = '${isDefault ? '' : path}@$kAppVersion';
      if (changed && settings.viewOf('lnkIcon', '') != lnkWant) {
        settings.view['lnkIcon'] = lnkWant;
        unawaited(AppIcon.refreshShortcuts(isDefault ? null : path).then((_) => lib.saveSettings()));
      }
    } catch (e) {
      AppLog.warn('Значок в цвете акцента не получился', e);
    }
  }

  /// Записать значок в файл программы: Cavey закрывается, значок меняется, проводник перезапускается.
  /// [relaunch] — открыть Cavey снова (кнопка в настройках); при обычном выходе — нет
  Future<void> applyExeIcon({required bool relaunch}) async {
    final isDefault = C.accent.value == C.defaultAccent.value;
    final ico = await AppIcon.prepare(store.dir, C.accent.value, isDefault: isDefault) ?? AppIcon.bundledIco();
    // Метку «значок сменён» ставит collectIconResult после запуска, когда скрипт сообщит, что получилось
    final started = await AppIcon.patchExeAfterExit(ico, relaunch: relaunch, token: _wantedExeIcon(), resultFile: _iconResultPath);
    if (relaunch && started) {
      await shutdown(patchIcon: false);
    } else if (relaunch) {
      AppLog.warn('Значок файла программы: замена не запустилась, перезапуск отменён');
    }
  }

  /// Полный выход (из меню трея или по крестику, если трей выключен): сохраняем, что не сохранено, и закрываемся.
  /// Если значок файла программы ещё не в цвете акцента — он меняется сразу после выхода
  bool _shuttingDown = false;

  Future<void> shutdown({bool patchIcon = true}) async {
    if (_shuttingDown) return;
    _shuttingDown = true;
    final clock = Stopwatch()..start();
    AppLog.info('Выход: начало');
    tray.beginQuit();
    taskbar.dispose();

    Future<void> step(String name, Future<void> Function() work, {Duration? budget}) async {
      final elapsed = Stopwatch()..start();
      try {
        final task = Future<void>.sync(work);
        await (budget == null ? task : task.timeout(budget));
        AppLog.info('Выход: $name — ${elapsed.elapsedMilliseconds} мс');
      } catch (e) {
        AppLog.warn('Выход: $name — ${elapsed.elapsedMilliseconds} мс', e);
      }
    }

    // Hide before touching disk/network. Unlike minimizing to tray this is
    // permanent, so tray requests and duplicate quit events are blocked.
    trayHidden.value = true;
    await step('скрытие окна', windowManager.hide, budget: const Duration(milliseconds: 700));

    // Save local state before network operations. Never cut these writes off
    // with an arbitrary timeout; the window is already out of the user's way.
    await Future.wait([
      step('сессия', player.flushSession),
      step('волна', wave.flush),
      step('статистика', social.flushLocal),
      step('журнал библиотеки', lib.persistForExit),
    ]);

    // Slow cloud/notification servers must not keep the application alive
    // for several seconds each. The local pending operation journal survives.
    await Future.wait([
      step('джем', jam.shutdown, budget: const Duration(milliseconds: 1500)),
      step('звук', player.pause, budget: const Duration(milliseconds: 700)),
      step('синхронизация', lib.flushNow, budget: const Duration(milliseconds: 1500)),
      if (patchIcon && exeIconPending && exeIconFails < 2)
        step('подготовка значка', () => applyExeIcon(relaunch: false),
            budget: const Duration(seconds: 2)),
    ]);
    await step('трей', tray.dispose, budget: const Duration(milliseconds: 500));
    AppLog.info('Выход: завершение за ${clock.elapsedMilliseconds} мс');
    await step('журнал', AppLog.flush, budget: const Duration(milliseconds: 700));
    await step('окно', windowManager.destroy, budget: const Duration(milliseconds: 700));
    exit(0);
  }

}

class Services extends InheritedWidget {
  final AppServices app;
  const Services({super.key, required this.app, required super.child});

  static AppServices of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Services>()!.app;

  @override
  bool updateShouldNotify(Services oldWidget) => oldWidget.app != app;
}

class CavePlayerApp extends StatelessWidget {
  final AppServices app;
  const CavePlayerApp({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    return Services(
      app: app,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        title: 'Cavey',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        // Стеклянный фон под всеми экранами, включая первый запуск и диалоги.
        // Выделяемый текст не должен менять указатель на «текстовый»: над ссылками остаётся рука, над остальным — стрелка
        // HiddenFreeze: пока окно свёрнуто или в трее, весь визуал стоит
        builder: (context, child) => HiddenFreeze(
          child: DefaultSelectionStyle(
          mouseCursor: MouseCursor.defer,
          child: Stack(children: [
            const Positioned.fill(child: AmbientBackground()),
            // Своя шапка окна сверху, всё остальное под ней — шапка сливается со стеклом
            Positioned.fill(
              child: Column(children: [
                if (WindowBar.enabled) const WindowBar(),
                Expanded(child: child ?? const SizedBox.shrink()),
              ]),
            ),
          ]),
          ),
        ),
        home: ListenableBuilder(
          listenable: Listenable.merge([app.accounts, app.lib]),
          builder: (context, _) {
            final vps = app.accounts is VpsAccountManager;
            if (vps && !(app.accounts as VpsAccountManager).ready) return const VpsWelcomeScreen();
            if (!app.accounts.configured) return const SetupScreen();
            if (app.accounts.accounts.isEmpty) return vps ? const VpsWelcomeScreen() : const WelcomeScreen();
            if (!app.lib.hasHub) return const HubScreen();
            return const Shell();
          },
        ),
      ),
    );
  }
}
