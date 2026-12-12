import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/player.dart';

/// Связь с Android: выбор аудиофайлов, «Поделиться» → Cavey и виджеты рабочего стола.
/// Нативная часть — tool/android/MainActivity.kt и CaveyWidgets.kt
class PhoneBridge {
  static const _files = MethodChannel('cavey/files');
  static const _share = MethodChannel('cavey/share');
  static const _widget = MethodChannel('cavey/widget');

  /// Системное окно выбора аудио (можно несколько). Файлы копируются во временную папку приложения
  static Future<List<String>> pickAudio() async {
    try {
      final r = await _files.invokeListMethod<String>('pickAudio');
      return r ?? const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// Одна картинка или GIF из галереи / файлов; null — ничего не выбрали
  static Future<String?> pickImage() async {
    try {
      final r = await _files.invokeListMethod<String>('pickImage');
      return (r == null || r.isEmpty) ? null : r.first;
    } on MissingPluginException {
      return null;
    }
  }

  /// Временные копии больше не нужны (загрузка закончилась)
  static Future<void> cleanup() async {
    try {
      await _files.invokeMethod<void>('cleanup');
    } catch (_) {}
  }

  static void Function(String text)? onSharedText;
  static void Function(List<String> paths)? onSharedFiles;
  static void Function(String action)? onWidgetAction;
  static bool _listening = false;

  /// Подписка на события от Android и то, что пришло ещё до запуска интерфейса
  static Future<void> listen() async {
    if (!_listening) {
      _listening = true;
      _share.setMethodCallHandler((call) async {
        if (call.method == 'text' && call.arguments is String) onSharedText?.call(call.arguments as String);
        if (call.method == 'files' && call.arguments is List) {
          onSharedFiles?.call([for (final x in call.arguments as List) '$x']);
        }
      });
      _widget.setMethodCallHandler((call) async {
        if (call.method == 'action' && call.arguments is String) onWidgetAction?.call(call.arguments as String);
      });
    }
    try {
      final m = await _share.invokeMapMethod<String, dynamic>('initial');
      final text = m?['text'];
      final files = m?['files'];
      if (text is String && text.isNotEmpty) onSharedText?.call(text);
      if (files is List && files.isNotEmpty) onSharedFiles?.call([for (final x in files) '$x']);
    } catch (_) {}
    try {
      final a = await _widget.invokeMethod<String>('initialAction');
      if (a != null && a.isNotEmpty) onWidgetAction?.call(a);
    } catch (_) {}
  }

  static String _lastWidget = '';

  /// Виджеты рабочего стола: название, исполнитель, играет ли и путь к обложке. Одинаковое не шлём
  /// [progress] — доля прослушанного 0…1000 для полоски на плашке, [pos] — где остановились («1:18»)
  static void updateWidgets({required String title, required String artist, required bool playing, String? cover, int progress = 0, String pos = ''}) {
    final key = '$title|$artist|$playing|$cover|$progress|$pos';
    if (key == _lastWidget) return;
    _lastWidget = key;
    _widget.invokeMethod<void>('update', {'title': title, 'artist': artist, 'playing': playing, 'cover': cover, 'progress': progress, 'pos': pos}).catchError((Object _) {});
  }
}

/// Ссылка из текста, которым поделились («Послушай: https://…»)
String? firstLink(String text) => RegExp(r'https?://\S+').firstMatch(text)?.group(0);

/// Таймер сна: через N минут или в конце трека музыка встаёт на паузу
class SleepTimer extends ChangeNotifier {
  SleepTimer(this.player);
  final PlayerController player;

  static final Map<PlayerController, SleepTimer> _all = {};
  static SleepTimer of(PlayerController p) => _all.putIfAbsent(p, () => SleepTimer(p));

  Timer? _timer;
  DateTime? until;
  bool endOfTrack = false;
  String? _trackAtStart;

  bool get active => until != null || endOfTrack;

  Duration get left {
    final u = until;
    if (u == null) return Duration.zero;
    final d = u.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  void setMinutes(int minutes) {
    cancel(notify: false);
    until = DateTime.now().add(Duration(minutes: minutes));
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (left == Duration.zero) {
        unawaited(player.pause());
        cancel();
      } else {
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void setEndOfTrack() {
    cancel(notify: false);
    endOfTrack = true;
    _trackAtStart = player.current?.id;
    player.addListener(_watch);
    notifyListeners();
  }

  void _watch() {
    if (!endOfTrack) return;
    if (player.current?.id != _trackAtStart) {
      unawaited(player.pause());
      cancel();
    }
  }

  void cancel({bool notify = true}) {
    _timer?.cancel();
    _timer = null;
    until = null;
    if (endOfTrack) player.removeListener(_watch);
    endOfTrack = false;
    if (notify) notifyListeners();
  }

  String get label {
    if (endOfTrack) return 'До конца трека';
    final m = (left.inSeconds / 60).ceil();
    return m <= 0 ? '' : '$m мин';
  }
}
