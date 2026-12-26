import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'vps_main.dart' as vps;
import 'ui/smooth_scroll.dart';
import 'core/autostart.dart';
import 'core/log.dart';
import 'core/perf.dart';
import 'core/render_performance.dart';
import 'ui/ambient.dart';
import 'ui/fields/engine.dart';
import 'core/beat_map.dart';
import 'core/visibility.dart';
import 'core/share_link.dart';
import 'core/single_instance.dart';
import 'core/window_style.dart';

/// Автозапуск в трей: ждём, пока значок встанет, и прячем окно. Не встал — окно остаётся, чтобы не потерять приложение
Future<void> _hideToTray(AppServices app) async {
  for (var i = 0; i < 40 && !app.tray.ready; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  if (!app.tray.ready) {
    AppLog.warn('Автозапуск в трей: значок не появился, окно оставлено на экране');
    return;
  }
  try {
    await windowManager.hide();
  } catch (e) {
    AppLog.warn('Автозапуск в трей: окно не спряталось', e);
  }
}

Future<void> main(List<String> args) async {
  if(Platform.isWindows&&args.contains('--vps')){await vps.main();return;}
  runZonedGuarded(() async {
    CaveBinding.ensureInitialized();
    // Уже запущена другая копия (возможно, спрятанная в трее) — показываем её и выходим
    final link = linkFromArgs(args);
    // Автозапуск «в трей» (--tray): окно не показываем, а если Cavey уже запущена — ничего не делаем
    final startInTray = args.contains(Autostart.trayArg);
    if (!claimSingleInstance(link: link, quiet: startInTray)) exit(0);
    await AppLog.init();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      AppLog.error('Ошибка интерфейса', details.exception, details.stack);
    };
    // Ошибка в одном виджете не должна заливать серым прямоугольником всё вокруг: в сборке без отладки
    // (там по умолчанию серый прямоугольник) вместо упавшего виджета остаётся пустое место, а причина — в журнале
    if (kReleaseMode) ErrorWidget.builder = (details) => const SizedBox.shrink();
    PlatformDispatcher.instance.onError = (error, stack) {
      AppLog.error('Необработанная ошибка', error, stack);
      return true;
    };
    MediaKit.ensureInitialized();
    // Шрифты лежат в assets/fonts: без сети и без подмены системным шрифтом, если загрузка не удалась
    GoogleFonts.config.allowRuntimeFetching = false;
    try {
      await windowManager.ensureInitialized();
      // Системную шапку прячем: вместо неё своя, прозрачная, поверх стеклянного фона
      if (Platform.isWindows) {
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
        tintCaption();
      }
      // Окно нельзя сжать до пары пикселей: меньше этого вёрстка уже не помещается
      await windowManager.setMinimumSize(const Size(560, 440));
    } catch (e) {
      AppLog.warn('Окно: управление не запустилось', e);
    }
    PerfLog.configureImageCache();
    final app = await AppServices.create();
    // Keep all existing render optimizations, but never cap the UI globally.
    desktopRenderMode.value = DesktopRenderMode.native;
    if (app.settings.view.remove('render.performance') != null) {
      unawaited(app.lib.saveSettings());
    }
    PerfLog.renderDetails = () {
      final view = PlatformDispatcher.instance.views.firstOrNull;
      final size = view?.physicalSize;
      final refresh = PlatformDispatcher.instance.displays.firstOrNull?.refreshRate;
      return 'режим=${desktopRenderMode.value.name}, лимит=${CaveBinding.frameLimit ?? "native"} FPS, '
          'монитор=${refresh?.toStringAsFixed(1) ?? "?"} Гц, '
          'окно=${size?.width.toInt() ?? 0}×${size?.height.toInt() ?? 0}, '
          'DPR=${view?.devicePixelRatio.toStringAsFixed(2) ?? "?"}, '
          'фон=${AmbientScope.style.value}/${AmbientScope.mode.value}/${AmbientScope.quality.value}, '
          'эффективное качество=${FieldsEngine.instance.quality.name}, тексты=${app.player.lyricsOpen.value}, '
          'скрыто=${windowAway.value}, играет=${app.player.playing}';
    };
    AppLog.info('Рендер: ${PerfLog.renderDetails!()}');
    void logVisualChange() => scheduleMicrotask(() {
      AppLog.info('Смена настроек рендера: ${PerfLog.renderDetails!()}');
    });
    AmbientScope.style.addListener(logVisualChange);
    AmbientScope.mode.addListener(logVisualChange);
    AmbientScope.quality.addListener(logVisualChange);
    desktopRenderMode.addListener(logVisualChange);
    PerfLog.memoryDetails = () => 'обложки ${(app.covers.memoryBytes / 1048576).toStringAsFixed(1)} МиБ, '
        'ритм ${(BeatTracker.of(app.player).memoryBytes / 1048576).toStringAsFixed(1)} МиБ';
    app.covers.setLowMemory(windowAway.value);
    windowAway.addListener(() {
      PerfLog.configureImageCache(lowMemory: windowAway.value);
      app.covers.setLowMemory(windowAway.value);
    });
    if (link != null) app.incomingLink.value = link;
    runApp(CavePlayerApp(app: app));
    if (startInTray && Platform.isWindows) unawaited(_hideToTray(app));
  }, (error, stack) => AppLog.error('Необработанная ошибка', error, stack));
}
