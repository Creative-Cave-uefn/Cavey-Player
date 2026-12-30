import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Держит процесс живым, пока на телефоне идёт очередь загрузок: без foreground-сервиса
/// Android усыпляет/убивает свёрнутое приложение, и нативная скачка обрывается на середине.
///
/// Общий счётчик на обе качалки (YouTube + Deezer): сервис стартует с первой активной
/// очереди и останавливается, когда простаивают обе.
class MobileDownloadForeground {
  MobileDownloadForeground._();
  static const MethodChannel _channel = MethodChannel('cavey/downloads');
  static int _holders = 0;

  static bool get _supported => Platform.isAndroid;

  /// Очередь стала активной. Поднимает сервис, если он ещё не поднят.
  static Future<void> begin(String text) async {
    _holders++;
    if (!_supported || _holders != 1) return;
    try { await _channel.invokeMethod('start', {'text': text}); } catch (_) {}
  }

  /// Обновить текст уведомления (текущий трек). Только пока сервис держат.
  static Future<void> note(String text) async {
    if (!_supported || _holders <= 0) return;
    try { await _channel.invokeMethod('start', {'text': text}); } catch (_) {}
  }

  /// Очередь опустела. Останавливает сервис, когда отпущен последний держатель.
  static Future<void> end() async {
    if (_holders > 0) _holders--;
    if (!_supported || _holders != 0) return;
    try { await _channel.invokeMethod('stop'); } catch (_) {}
  }
}
