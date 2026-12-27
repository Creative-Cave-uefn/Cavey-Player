import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../core/models.dart';
import 'mobile_ambient_pixels.dart';
import '../core/log.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';

/// Источник открытой страницы. Отдельно от рендерера: профиль выбирает
/// баннер → аватар → цвет; коллекция — свою обложку → мозаику/обложку трека.
class MobileAmbientSource {
  const MobileAmbientSource({required this.key, this.files = const [], this.track, this.mosaic = const [], this.color});
  final String key;
  final List<String> files;
  final Track? track;
  final List<Track> mosaic;
  final Color? color;
  int get filePx => key.startsWith('profile:') ? 640 : 160;

  factory MobileAmbientSource.profile(String email, {String? banner, String? avatar, required Color color}) {
    final files = <String>{
      if (banner != null && banner.isNotEmpty) banner,
      if (avatar != null && avatar.isNotEmpty) avatar,
    }.toList(growable: false);
    return MobileAmbientSource(key: 'profile:$email:$banner:$avatar', files: files, color: color);
  }
}

/// Самый верхний контекстный фон важнее всех обычных фонов текущего трека.
/// Порядок открытия, а не время последней загрузки картинки, определяет владельца.
T? selectMobileAmbientOwner<T>(List<T> stack, bool Function(T) contextual, {bool Function(T)? preferTrack}) {
  for (final item in stack.reversed) {
    if ((preferTrack?.call(item) ?? false) || contextual(item)) return item;
  }
  return stack.isEmpty ? null : stack.last;
}

/// Whether a newly available file should supersede a lower priority texture.
/// Failed byte identities prevent an invalid cached picture causing a retry loop.
@visibleForTesting
bool shouldRefreshAmbientFile({
  required String? currentKey,
  required List<String> files,
  required Map<String, int?> failedVersions,
  required int? Function(String) availableVersion,
}) {
  for (final id in files) {
    if (currentKey == 'ambient-file:$id') return false;
    final version = availableVersion(id);
    if (version != null && (!failedVersions.containsKey(id) || failedVersions[id] != version)) return true;
  }
  return false;
}

/// Фон, как на ПК: обложка текущего трека один раз размывается в маленькую картинку,
/// дальше несколько её копий плавно вращаются и плывут (большой слой + три «пятна»).
/// На каждом кадре ничего не размывается, поэтому прокрутка не тормозит. Фон замирает,
/// когда приложение свёрнуто, и замедляется на паузе.
class MobileAmbient extends StatefulWidget {
  const MobileAmbient({super.key, required this.services, this.track, this.source, this.overlay = false, this.preferTrack = false, this.compactTint = false});
  final MobileServices services;

  /// Фон открытого поверх всего плеера: пока он есть, нижний фон стоит (его всё равно не видно)
  final bool overlay;
  /// An explicit playback surface uses the live track, even above a profile.
  final bool preferTrack;
  /// Small modal surfaces reuse the prepared base texture as a static tint.
  /// This avoids clearing through the modal's Material or starting another shader.
  final bool compactTint;

  /// Сколько сейчас открыто фонов-накладок
  static final ValueNotifier<int> overlays = ValueNotifier(0);

  // Полноэкранные настройки имеют непрозрачную подложку. Останавливаем
  // декоративный дрейф за ней, не меняя сохранённый режим и звук.
  static int _opaqueSettingsDepth = 0;
  static final ValueNotifier<bool> _opaqueSettings = ValueNotifier(false)..addListener(_modeChanged);

  static void setOpaqueSettings(bool opened) {
    if (opened) {
      _opaqueSettingsDepth++;
    } else if (_opaqueSettingsDepth > 0) {
      _opaqueSettingsDepth--;
    }
    _opaqueSettings.value = _opaqueSettingsDepth > 0;
  }

  /// Поведение фона из настроек «Плеер»: live — пятна плывут, пока играет музыка; soft и reactive — стоит.
  /// (Реактивный оттенок пока не рисуется: нативный фон его не умеет, фон просто стоит)
  static final ValueNotifier<String> mode = ValueNotifier('live')..addListener(_modeChanged);
  static void _modeChanged() {
    _MobileAmbientState._sentPlaying = null;
    if (native) {
      _MobileAmbientState._owner?._sendPlaying();
      // Settings routes and the foreground GL surface can change ownership in
      // the same frame. Reassert on the visible owner after the route update.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _MobileAmbientState._sentPlaying = null;
        _MobileAmbientState._owner?._sendPlaying();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  /// Чей цвет брать для фона. Если не задан — играющий сейчас трек (страница альбома задаёт обложку альбома)
  final Track? track;
  final MobileAmbientSource? source;

  /// Фон рисует Android под прозрачным Flutter (CaveyAmbient.kt): слои двигает система, а Flutter не
  /// перерисовывает весь экран на каждом кадре фона. Здесь только готовятся картинки
  static bool native = false;
  static const _channel = MethodChannel('cavey/ambient');

  /// Есть ли нативный фон (в старой нативной части его нет — тогда фон рисует Flutter, как раньше)
  static Future<void> init() async {
    try {
      native = await _channel.invokeMethod<bool>('ping') ?? false;
    } catch (_) {
      native = false;
    }
  }

  /// Заранее готовит фон для обложки [t] (размытие и картинки для нативного фона), пока страница только
  /// начинает открываться: фон альбома меняется во время перехода, а не после него
  static Future<void> prepare(MobileServices services, Track t) => _MobileAmbientState._prepare(services, t);

  static void offerProfileBanner(String email, String file, Uint8List bytes) {
    final state = _MobileAmbientState._profile(email);
    final files = state?.widget.source?.files;
    if (state == null || files == null || files.isEmpty || files.first != file) return;
    state._acceptBanner(file, bytes);
  }

  static Future<String> refreshProfile(String email) async {
    final state = _MobileAmbientState._profile(email);
    return state == null ? 'Фон профиля не активен.' : state._refreshProfile();
  }

  static Future<String> profileDiagnostics(String email) async {
    final state = _MobileAmbientState._profile(email);
    return state == null ? 'Фон профиля не активен.' : state._diagnostics();
  }

  @override
  State<MobileAmbient> createState() => _MobileAmbientState();
}



class _MobileAmbientState extends State<MobileAmbient> with WidgetsBindingObserver {
  static final Map<String, ui.Image> _cache = {};
  static final List<String> _order = [];
  static final Expando<List<ui.Image>> _blobs = Expando();

  final ValueNotifier<double> _clock = ValueNotifier(0);
  /// Часы фона: таймер на 15 раз в секунду, а не Ticker. Ticker будит движок на каждом кадре экрана
  /// (до 120 в секунду), и Flutter каждый раз заново собирает и растрирует всю сцену — даже когда фон
  /// пропускает кадр. Это съедало процессор на главном экране, пока играет музыка
  Timer? _timer;
  final Stopwatch _watch = Stopwatch();
  bool _running = false;
  double _speed = 0.8;
  bool _hidden = false;
  bool _settled = false;

  String? _key;
  String? _imageKey;
  bool _ready = false;
  bool _reduceMotion = false;
  ui.Image? _image;
  ui.Image? _paintedImage;
  int _seq = 0;
  Timer? _retry;
  int _attempts = 0;
  bool _syncingFiles = false;
  bool _fileRefreshQueued = false;
  Uint8List? _bannerBytes;
  String? _bannerFile;
  VoidCallback? _bannerWake;
  VoidCallback? _cancelBannerWait;
  bool _manualRefresh = false;
  String _profileStage = 'Ожидание изображения';
  late final ValueNotifier<bool> _profileWaiting = ValueNotifier(_isProfile && (widget.source?.files.isNotEmpty ?? false));
  final Map<String, int?> _failedFiles = {};

  /// Открытые фоны по порядку: виден последний (страница поверх страницы)
  static final List<_MobileAmbientState> _stack = [];
  static final Expando<List<Uint8List>> _png = Expando();
  static final Expando<Future<List<Uint8List>?>> _pngPending = Expando();
  static Object? _shown = const Object();
  static bool? _sentPlaying;
  static String? _shownKey;
  static int _pushSeq = 0;
  static int _sendSeq = 0;
  static final ValueNotifier<int> _sourceRevision = ValueNotifier(0);
  static bool _refreshQueued = false;

  bool get _contextual => widget.source != null || widget.track != null;
  bool get _isProfile => widget.source?.key.startsWith('profile:') ?? false;
  static _MobileAmbientState? _profile(String email) {
    for (final s in _stack.reversed) {
      if (s.mounted && (s.widget.source?.key.startsWith('profile:$email:') ?? false)) return s;
    }
    return null;
  }
  static final Expando<({String sourceColor, String textureColor})> _profileColors = Expando();
  static _MobileAmbientState? get _owner => selectMobileAmbientOwner(_stack, (s) => s._contextual, preferTrack: (s) => s.widget.preferTrack);

  // The fallback still draws only its top visible layer. Notify it after
  // build/dispose, so changing route ownership never calls setState mid-build.
  static void _refreshOwners() {
    if (MobileAmbient.native) {
      final owner = _owner;
      owner?._sendPlaying();
      owner?._push();
      owner?._coversChanged();
      return;
    }
    if (_refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      _sourceRevision.value++;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  ui.Image? get _visibleImage {
    if (!widget.overlay || _contextual || widget.preferTrack) return _image;
    final owner = _owner;
    return owner != null && !identical(owner, this) ? owner._image : _image;
  }

  void _ownershipChanged() {
    if (!mounted) return;
    _updateTicker();
    if (identical(_owner, this)) _coversChanged();
    if (!identical(_paintedImage, _visibleImage)) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.services.player.addListener(_changed);
    if (widget.source?.files.isNotEmpty ?? false) widget.services.covers.addListener(_coversChanged);
    _stack.add(this);
    if (MobileAmbient.native) {
      _sync();
      _refreshOwners();
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    MobileAmbient._opaqueSettings.addListener(_updateTicker);
    MobileAmbient.mode.addListener(_updateTicker);
    _sourceRevision.addListener(_ownershipChanged);
    if (widget.overlay) MobileAmbient.overlays.value++;
    _updateTicker();
    _sync();
    _refreshOwners();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion == reduce) return;
    _reduceMotion = reduce;
    if (MobileAmbient.native) {
      _owner?._sendPlaying();
    } else {
      _updateTicker();
    }
  }

  @override
  void didUpdateWidget(MobileAmbient old) {
    super.didUpdateWidget(old);
    final watchedBefore = old.source?.files.isNotEmpty ?? false;
    final watchedNow = widget.source?.files.isNotEmpty ?? false;
    if (watchedBefore && !watchedNow) old.services.covers.removeListener(_coversChanged);
    if (!watchedBefore && watchedNow) widget.services.covers.addListener(_coversChanged);
    if (old.track?.id != widget.track?.id || old.source?.key != widget.source?.key || old.preferTrack != widget.preferTrack) {
      _sync();
      _refreshOwners();
    }
  }

  @override
  void dispose() {
    widget.services.player.removeListener(_changed);
    if (widget.source?.files.isNotEmpty ?? false) widget.services.covers.removeListener(_coversChanged);
    _stack.remove(this);
    _seq++;
    _cancelBannerWait?.call();
    _retry?.cancel();
    _timer?.cancel();
    if (!MobileAmbient.native) {
      WidgetsBinding.instance.removeObserver(this);
      MobileAmbient._opaqueSettings.removeListener(_updateTicker);
      MobileAmbient.mode.removeListener(_updateTicker);
      _sourceRevision.removeListener(_ownershipChanged);
      if (widget.overlay) MobileAmbient.overlays.value--;
    }
    _clock.dispose();
    _profileWaiting.dispose();
    _refreshOwners();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _hidden = state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.inactive;
    _updateTicker();
  }

  void _acceptBanner(String file, Uint8List bytes) {
    _bannerFile = file;
    _bannerBytes = bytes;
    _bannerWake?.call();
    scheduleMicrotask(() {
      if (mounted && _isProfile) _coversChanged();
    });
  }

  Future<String> _refreshProfile() async {
    if (_manualRefresh) return 'Обновление фона уже выполняется.';
    _manualRefresh = true;
    try {
      final source = widget.source;
      if (source == null) return 'Нет источника фона.';
      for (final file in source.files) {
        final key = 'profile-art:$file';
        _cache.remove(key);
        _order.remove(key);
      }
      _attempts = 0;
      _failedFiles.clear();
      _ready = false;
      _profileStage = 'Повторная подготовка';
      _profileWaiting.value = true;
      await _sync(retry: true);
      if (mounted && identical(_owner, this) && MobileAmbient.native) await _push();
      if (!mounted) return 'Профиль закрыт.';
      return _diagnostics();
    } finally {
      _manualRefresh = false;
    }
  }

  Future<String> _diagnostics() async {
    final files = widget.source?.files ?? const <String>[];
    final index = files.indexWhere((id) => _imageKey == _fileKey(id));
    final label = index == 0 ? 'Основное изображение профиля' :
        index > 0 ? 'Запасное изображение профиля' : 'Запасной цвет / нет изображения';
    final image = _image;
    final colors = image == null ? null : _profileColors[image];
    String nativeStatus = MobileAmbient.native ? 'Нет подтверждения' : 'Flutter fallback';
    if (MobileAmbient.native) {
      try {
        final status = await MobileAmbient._channel.invokeMapMethod<String, dynamic>('status');
        final expected = _nativeKey(image, _imageKey);
        nativeStatus = status != null && status['rendered'] == expected ? 'Текстура отрисована' :
            status != null && status['requested'] == expected ? 'Текстура ожидает GL' : 'Выбран другой источник';
      } catch (_) {
        nativeStatus = 'Статус GL недоступен';
      }
    }
    return [
      'Источник: $label',
      'Состояние: $_profileStage',
      'Исходный RGB: ${colors?.sourceColor ?? '—'}',
      'RGB основной текстуры: ${colors?.textureColor ?? '—'}',
      'OpenGL: $nativeStatus',
    ].join('\n');
  }

  Uint8List? _fileBytes(MobileAmbientSource source, String id) {
    if (_isProfile && id == _bannerFile && _bannerBytes != null) return _bannerBytes;
    final covers = widget.services.covers;
    return covers.peekFile(id, px: source.filePx);
  }

  bool _needsFileRefresh(MobileAmbientSource source) => shouldRefreshAmbientFile(
    currentKey: _ready ? _imageKey : null,
    files: source.files,
    failedVersions: _failedFiles,
    availableVersion: (id) {
      final bytes = _fileBytes(source, id);
      return bytes == null ? null : identityHashCode(bytes);
    },
  );

  void _coversChanged() {
    final source = widget.source;
    if (!mounted || source == null || _syncingFiles || _fileRefreshQueued ||
        !identical(_owner, this) || !_needsFileRefresh(source)) return;
    _fileRefreshQueued = true;
    // Cover notifications may run during build. Coalesce and defer any update.
    scheduleMicrotask(() {
      _fileRefreshQueued = false;
      if (!mounted || _syncingFiles || widget.source?.key != source.key ||
          !identical(_owner, this) || !_needsFileRefresh(source)) return;
      _attempts = 0;
      if (_isProfile) _profileWaiting.value = true;
      unawaited(_sync(retry: true));
    });
  }

  void _changed() {
    // A profile/collection source changes only with its metadata, not on
    // position notifications or when the playing track changes.
    if (!_contextual) _sync();
    if (MobileAmbient.native) {
      _owner?._sendPlaying();
    } else {
      _updateTicker();
    }
  }

  void _sendPlaying() {
    if (!MobileAmbient.native) return;
    // Спокойный фон: для системы музыка «на паузе», пятна стоят
    final on = widget.services.player.playing && MobileAmbient.mode.value == 'live' && !MobileAmbient._opaqueSettings.value && !_reduceMotion;
    if (_sentPlaying == on) return;
    _sentPlaying = on;
    MobileAmbient._channel.invokeMethod('playing', on).catchError((_) {
      if (_sentPlaying == on) _sentPlaying = null;
      return null;
    });
  }

  void _setImage(ui.Image? img, {String? imageKey}) {
    if (!mounted) return;
    final nextKey = imageKey ?? _key;
    if (!_ready || !identical(img, _image) || nextKey != _imageKey) {
      void update() {
        _image = img;
        _imageKey = nextKey;
        _ready = true;
      }
      if (MobileAmbient.native && !widget.compactTint) {
        update();
      } else {
        setState(update);
      }
      if (MobileAmbient.native) {
        if (identical(_owner, this)) _push();
      } else {
        if (_isProfile) _profileWaiting.value = false;
        _refreshOwners();
      }
    }
  }

  static String? _nativeKey(ui.Image? img, String? key) =>
      img == null ? null : '$key@${identityHashCode(img)}';

  Future<void> _confirmProfileRender(String? expected, int push) async {
    if (!_isProfile || !_profileWaiting.value) return;
    for (var i = 0; i < 30; i++) {
      if (!mounted || push != _pushSeq || !identical(_owner, this)) return;
      try {
        final status = await MobileAmbient._channel.invokeMapMethod<String, dynamic>('status');
        if (!mounted || push != _pushSeq || !identical(_owner, this)) return;
        if (status != null && status['rendered'] == expected && status['requested'] == expected) {
          _profileWaiting.value = false;
          return;
        }
      } catch (_) { break; }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (mounted && push == _pushSeq && identical(_owner, this)) {
      _profileStage = 'OpenGL не подтвердил готовность. Обновите фон.';
      _profileWaiting.value = false;
    }
  }

  /// Отдать свою картинку нативному фону, если этот фон сейчас сверху
  Future<void> _push() async {
    if (!MobileAmbient.native || !mounted || !identical(_owner, this) || !_ready) return;
    final img = _image;
    final key = img == null ? null : _imageKey;
    // Invalidate pending pushes even if this source is already displayed.
    final push = ++_pushSeq;
    final nativeKey = _nativeKey(img, key);
    if (identical(_shown, img) && _shownKey == key) {
      await _confirmProfileRender(nativeKey, push);
      return;
    }
    List<Uint8List>? images;
    if (img != null) {
      images = await _encodeLayers(img);
      if (images == null) {
        if (mounted && _isProfile && push == _pushSeq) {
          _profileStage = 'Не удалось подготовить PNG текстуры';
          _profileWaiting.value = false;
        }
        return;
      }
      if (!mounted || push != _pushSeq || !identical(_image, img) || !identical(_owner, this)) return;
    }
    if (push != _pushSeq || !identical(_owner, this)) return;
    // Track the last request sent, not just its asynchronously acknowledged
    // result. Otherwise A → B → A can incorrectly skip the final update.
    final sent = ++_sendSeq;
    _shown = img;
    _shownKey = key;
    try {
      final ok = await MobileAmbient._channel.invokeMethod<bool>('show', {'key': nativeKey, 'images': images});
      if (ok != true) throw StateError('Native ambient rejected texture');
      await _confirmProfileRender(nativeKey, push);
    } catch (e) {
      if (sent == _sendSeq) {
        _shown = const Object();
        _shownKey = null;
      }
      if (mounted && _isProfile && push == _pushSeq) {
        _profileStage = 'Ошибка передачи текстур OpenGL';
        _profileWaiting.value = false;
      }
      AppLog.warn('Ambient: native texture update failed', e);
    }
  }

  void _updateTicker() {
    if (!mounted || MobileAmbient.native) return;
    final moving = widget.services.player.playing && MobileAmbient.mode.value == 'live';
    final paused = !moving && _settled;
    if (moving) _settled = false;
    final covered = _stack.isNotEmpty && !identical(_stack.last, this);
    final mute = widget.compactTint || _hidden || paused || covered || MobileAmbient._opaqueSettings.value || _reduceMotion;
    if (_running == !mute) return;
    _running = !mute;
    _timer?.cancel();
    _timer = null;
    if (_running) {
      _watch
        ..reset()
        ..start();
      // 15 кадров в секунду: движение медленное, разницы почти не видно
      _timer = Timer.periodic(const Duration(microseconds: 1000000 ~/ 15), (_) => _onTick());
    } else {
      _watch.stop();
    }
  }

  void _onTick() {
    final dt = _watch.elapsedMicroseconds / 1e6;
    _watch
      ..reset()
      ..start();
    final playing = widget.services.player.playing && MobileAmbient.mode.value == 'live';
    final target = playing ? 1.0 : 0.0;
    _speed += (target - _speed) * math.min(1.0, dt * 0.8);
    _clock.value += math.min(dt, 0.1) * _speed;
    if (!playing && _speed < 0.03) {
      _settled = true;
      _updateTicker();
    }
  }

  static void _remember(String key, ui.Image img) {
    if (_cache.containsKey(key)) return;
    _cache[key] = img;
    _order.add(key);
    if (_order.length > 16) _cache.remove(_order.removeAt(0));
  }

  // Deduplicate expensive decode/blur work across the track cache, profiles
  // and a collection opening while its cover is already being prepared.
  static final Map<String, Future<ui.Image?>> _pending = {};
  static Future<ui.Image?> _cached(String key, Future<ui.Image?> Function() load) {
    final hit = _cache[key];
    if (hit != null) return Future.value(hit);
    return _pending.putIfAbsent(key, () async {
      try {
        final image = await load();
        if (image != null) _remember(key, image);
        return image;
      } catch (_) {
        return null;
      } finally {
        _pending.remove(key);
      }
    });
  }

  static Future<ui.Image?> _trackImage(MobileServices services, Track t) {
    final covers = services.covers;
    return _cached(covers.keyOf(t), () async {
      final bytes = covers.peek(t, px: 160) ?? await covers.forTrack(t, px: 160);
      return bytes == null ? null : await _blurred(await _decode(bytes));
    });
  }

  static String _fileKey(String id) => 'ambient-file:$id';
  static String _colorKey(Color color) => 'ambient-color:${color.value}';
  static String _mosaicKey(MobileServices services, List<Track> tracks) =>
      'ambient-mosaic:${tracks.map(services.covers.keyOf).join("|")}';

  static Future<ui.Image?> _fileImage(MobileServices services, String id, {int px = 160}) {
    final covers = services.covers;
    return _cached(_fileKey(id), () async {
      // Same resolution and file as the visible banner. Do not select an
      // independent smaller thumbnail when preparing a profile background.
      final bytes = covers.peekFile(id, px: px) ??
          await covers.forFile(id, px: px, fullscreen: true);
      if (bytes == null) return null;
      try {
        return await _blurred(await _decode(bytes));
      } catch (e) {
        AppLog.warn('Ambient: cannot decode profile/collection artwork', e);
        return null;
      }
    });
  }

  Future<Uint8List?> _waitProfileBytes(MobileAmbientSource source, String id, {required bool wait}) async {
    final covers = widget.services.covers;
    Uint8List? peek() => _fileBytes(source, id) ?? covers.peekFile(id);
    final hit = peek();
    if (hit != null) return hit;
    if (!wait) return covers.forFile(id, px: source.filePx, fullscreen: true);
    final done = Completer<Uint8List?>();
    void check() {
      if (!mounted) { if (!done.isCompleted) done.complete(null); return; }
      final bytes = peek();
      if (bytes != null && !done.isCompleted) done.complete(bytes);
    }
    covers.addListener(check);
    _bannerWake = check;
    void cancel() { if (!done.isCompleted) done.complete(null); }
    _cancelBannerWait = cancel;
    try {
      unawaited(covers.forFile(id, px: source.filePx, fullscreen: true).then<void>((bytes) {
        if (bytes != null && !done.isCompleted) done.complete(bytes);
      }, onError: (Object _) {}));
      check();
      return await done.future.timeout(const Duration(seconds: 30), onTimeout: () => null);
    } finally {
      covers.removeListener(check);
      if (identical(_bannerWake, check)) _bannerWake = null;
      if (identical(_cancelBannerWait, cancel)) _cancelBannerWait = null;
    }
  }

  Future<ui.Image?> _profileFileImage(MobileAmbientSource source, String file, {required bool wait}) =>
      _cached('profile-art:$file', () async {
        final bytes = await _waitProfileBytes(source, file, wait: wait);
        if (bytes == null) return null;
        ui.Image? original;
        try {
          original = await _decode(bytes);
        } catch (e) {
          AppLog.warn('Ambient: profile first-frame decode failed', e);
          return null;
        }
        if (original == null) return null;
        final decoded = <ui.Image>[];
        try {
          final raw = await original.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
          if (raw == null) return null;
          final layers = await compute(prepareProfileTextures, (
            bytes: raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
            width: original.width, height: original.height,
          ));
          for (final png in layers.pngs) {
            final image = await _decode(png);
            if (image == null) return null;
            decoded.add(image);
          }
          final base = decoded.first;
          _blobs[base] = decoded.skip(1).toList(growable: false);
          _png[base] = layers.pngs;
          _profileColors[base] = (sourceColor: layers.sourceColor, textureColor: layers.textureColor);
          decoded.clear();
          return base;
        } catch (e) {
          AppLog.warn('Ambient: profile CPU texture preparation failed', e);
          return null;
        } finally {
          original.dispose();
          for (final image in decoded) image.dispose();
        }
      });

  static Future<ui.Image?> _colorImage(Color color) => _cached(_colorKey(color), () async {
    // Generate a small source texture, not an additional renderer.
    const rect = Rect.fromLTWH(0, 0, 96, 96);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(rect, Paint()..shader = RadialGradient(
      center: const Alignment(-0.45, -0.5),
      radius: 1.3,
      colors: [color, Color.lerp(color, C.bg, 0.5)!, C.bg],
    ).createShader(rect));
    final picture = recorder.endRecording();
    try {
      return _blurred(await picture.toImage(96, 96));
    } finally {
      picture.dispose();
    }
  });

  static Future<ui.Image?> _mosaicImage(MobileServices services, List<Track> tracks) {
    final covers = services.covers;
    final key = _mosaicKey(services, tracks);
    return _cached(key, () async {
      if (tracks.length != 4) return null;
      final decoded = <ui.Image>[];
      try {
        for (final track in tracks) {
          final bytes = covers.peek(track, px: 160) ?? await covers.forTrack(track, px: 160);
          if (bytes == null) return null;
          final image = await _decode(bytes);
          if (image == null) return null;
          decoded.add(image);
        }
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        for (var i = 0; i < decoded.length; i++) {
          final img = decoded[i];
          final side = math.min(img.width, img.height).toDouble();
          canvas.drawImageRect(img,
            Rect.fromCenter(center: Offset(img.width / 2, img.height / 2), width: side, height: side),
            Rect.fromLTWH((i % 2) * 48.0, (i ~/ 2) * 48.0, 48, 48),
            Paint()..filterQuality = FilterQuality.low);
        }
        final picture = recorder.endRecording();
        try {
          return _blurred(await picture.toImage(96, 96));
        } finally {
          picture.dispose();
        }
      } finally {
        for (final image in decoded) {
          image.dispose();
        }
      }
    });
  }

  void _retrySource(String key, int seq) {
    if (!mounted || seq != _seq || _attempts >= 4) return;
    _attempts++;
    _retry = Timer(Duration(seconds: 3 * _attempts), () {
      if (!mounted || seq != _seq || _key != key) return;
      _sync(retry: true);
    });
  }

  Future<void> _sync({bool retry = false}) async {
    final source = widget.source;
    final services = widget.services;
    final t = source == null ? (widget.track ?? services.player.current) : source.track;
    final key = source?.key ?? (t == null ? null : services.covers.keyOf(t));
    if (!retry && key == _key && (_ready || _seq > 0)) return;
    if (key != _key) {
      _attempts = 0;
      _failedFiles.clear();
      _ready = false;
      if (_isProfile) {
        _profileStage = 'Ожидание изображения';
        _profileWaiting.value = source?.files.isNotEmpty ?? false;
      }
    }
    _key = key;
    final seq = ++_seq;
    _cancelBannerWait?.call();
    _retry?.cancel();
    bool valid() => mounted && seq == _seq;
    _syncingFiles = source?.files.isNotEmpty ?? false;

    try {
      if (source == null) {
        if (t == null) {
          _setImage(null);
          return;
        }
        final image = await _trackImage(services, t);
        if (!valid()) return;
        _setImage(image);
        if (image == null && key != null) {
          _retrySource(key, seq);
        } else {
          _attempts = 0;
        }
        return;
      }

      // Prefer already prepared textures. Never flash the fallback color when
      // returning to a cached profile or opening a prefetched album.
      if (!retry && !_isProfile) {
        final candidates = [
          for (final file in source.files) _fileKey(file),
          if (source.mosaic.isNotEmpty) _mosaicKey(services, source.mosaic),
          if (t != null) services.covers.keyOf(t),
          if (source.color != null) _colorKey(source.color!),
        ];
        for (final candidate in candidates) {
          final image = _cache[candidate];
          if (image == null) continue;
          _setImage(image, imageKey: candidate);
          break;
        }
      }

      var missed = false;
      for (final file in source.files) {
        final before = _fileBytes(source, file);
        if (_isProfile) _profileStage = 'Подготовка текстур изображения';
        final image = _isProfile
            ? await _profileFileImage(source, file, wait: (!retry || _manualRefresh) && !missed)
            : await _fileImage(services, file, px: source.filePx);
        if (!valid()) return;
        if (image == null) {
          final attempted = before ?? _fileBytes(source, file);
          _failedFiles[file] = attempted == null ? null : identityHashCode(attempted);
          missed = true;
          continue;
        }
        _failedFiles.remove(file);
        if (_isProfile) _profileStage = missed ? 'Подготовлено запасное изображение' : 'Текстуры изображения готовы';
        _setImage(image, imageKey: _fileKey(file));
        if (missed) {
          _retrySource(key!, seq);
        } else {
          _attempts = 0;
        }
        return;
      }
      if (source.mosaic.isNotEmpty) {
        final image = await _mosaicImage(services, source.mosaic);
        if (!valid()) return;
        if (image != null) {
          _setImage(image, imageKey: _mosaicKey(services, source.mosaic));
          if (missed) {
            _retrySource(key!, seq);
          } else {
            _attempts = 0;
          }
          return;
        }
        missed = true;
      }
      if (t != null) {
        final image = await _trackImage(services, t);
        if (!valid()) return;
        if (image != null) {
          _setImage(image, imageKey: services.covers.keyOf(t));
          if (missed) {
            _retrySource(key!, seq);
          } else {
            _attempts = 0;
          }
          return;
        }
        missed = true;
      }
      if (source.color != null) {
        final image = await _colorImage(source.color!);
        if (!valid()) return;
        if (_isProfile) _profileStage = 'Основное изображение недоступно; запасной цвет';
        _setImage(image, imageKey: _colorKey(source.color!));
      } else {
        _setImage(null);
      }
      if (missed) _retrySource(key!, seq);
    } finally {
      if (valid()) {
        _syncingFiles = false;
        // A banner can finish loading while its fallback is being prepared.
        // Re-evaluate only on newly available data, even after retries expire.
        _coversChanged();
      }
    }
  }

  static Future<List<Uint8List>?> _encodeLayers(ui.Image img) async {
    final cached = _png[img];
    if (cached != null) return cached;
    final pending = _pngPending[img];
    if (pending != null) return pending;
    final future = () async {
      try {
        final out = <Uint8List>[];
        for (final layer in [img, ...?_blobs[img]]) {
          final bytes = await layer.toByteData(format: ui.ImageByteFormat.png);
          if (bytes == null) return null;
          out.add(bytes.buffer.asUint8List());
        }
        return _png[img] = out;
      } catch (_) {
        return null;
      }
    }();
    _pngPending[img] = future;
    try {
      return await future;
    } finally {
      _pngPending[img] = null;
    }
  }

  static final Set<String> _preparing = {};
  static Future<void> _prepare(MobileServices services, Track t) async {
    final key = services.covers.keyOf(t);
    if (!_preparing.add(key)) return;
    try {
      final img = await _trackImage(services, t);
      if (img == null) return;
      if (MobileAmbient.native) await _encodeLayers(img);
    } catch (_) {
    } finally {
      _preparing.remove(key);
    }
  }

  static Future<ui.Image?> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 96, allowUpscaling: false);
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  /// Насыщенность и контраст: после сильного размытия цвета сходятся к серому, здесь их возвращаем
  static ColorFilter _vivid({double sat = 1.45, double contrast = 1.15}) {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final k = contrast, o = 128 * (1 - contrast);
    List<double> row(double r, double g, double b) => [k * r, k * g, k * b, 0, o];
    return ColorFilter.matrix([
      ...row(lr * (1 - sat) + sat, lg * (1 - sat), lb * (1 - sat)),
      ...row(lr * (1 - sat), lg * (1 - sat) + sat, lb * (1 - sat)),
      ...row(lr * (1 - sat), lg * (1 - sat), lb * (1 - sat) + sat),
      0, 0, 0, 1, 0,
    ]);
  }

  /// Размывает [part] картинки (доли 0..1) в квадрат [size]; [fade] — края уходят в прозрачность
  static Future<ui.Image> _blurPart(ui.Image src, Rect part, {required double sigma, bool fade = false}) async {
    const size = 288.0;
    final w = src.width.toDouble(), h = src.height.toDouble();
    final from = Rect.fromLTRB(part.left * w, part.top * h, part.right * w, part.bottom * h);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.saveLayer(const Rect.fromLTWH(0, 0, size, size), Paint()..colorFilter = _vivid());
    canvas.drawImageRect(
        src,
        from,
        const Rect.fromLTWH(-44, -44, size + 88, size + 88),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp));
    canvas.restore();
    if (fade) {
      const r = Rect.fromLTWH(0, 0, size, size);
      canvas.drawRect(
        r,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = RadialGradient(colors: _fadeColors(Colors.white), stops: _fadeStops()).createShader(r),
      );
    }
    final picture = rec.endRecording();
    try {
      return await picture.toImage(size.toInt(), size.toInt());
    } finally {
      picture.dispose();
    }
  }

  /// Основа — вся обложка; пятна — разные её углы, у каждого свой цвет. Раньше все слои были одной и той же
  /// картинкой, и фон сливался в один оттенок
  static Future<ui.Image?> _blurred(ui.Image? src) async {
    if (src == null) return null;
    try {
      final base = await _blurPart(src, const Rect.fromLTWH(0, 0, 1, 1), sigma: 26);
      _blobs[base] = [
        await _blurPart(src, const Rect.fromLTWH(0, 0, 0.55, 0.55), sigma: 18, fade: true),
        await _blurPart(src, const Rect.fromLTWH(0.45, 0.45, 0.55, 0.55), sigma: 18, fade: true),
        await _blurPart(src, const Rect.fromLTWH(0.45, 0, 0.55, 0.55), sigma: 18, fade: true),
      ];
      return base;
    } catch (_) {
      return null;
    } finally {
      src.dispose();
    }
  }

  static List<Color> _fadeColors(Color c, {int steps = 16}) => [
        for (var i = 0; i <= steps; i++)
          () {
            final t = i / steps;
            return c.withValues(alpha: c.a * (1 - t * t * (3 - 2 * t)));
          }(),
      ];

  static List<double> _fadeStops({int steps = 16}) => [for (var i = 0; i <= steps; i++) i / steps];

  @override
  Widget build(BuildContext context) {
    if (widget.compactTint) {
      return ColoredBox(color: C.bg, child: _image == null
          ? const SizedBox.expand()
          : RawImage(image: _image, fit: BoxFit.cover, filterQuality: FilterQuality.low));
    }
    if (MobileAmbient.native) {
      // Страница поверх другой стирает всё под собой до нативного фона — так нижние страницы не просвечивают
      final hole = widget.overlay ? const CustomPaint(painter: _Hole(), child: SizedBox.expand()) : const SizedBox.expand();
      if (!_isProfile) return hole;
      return Stack(fit: StackFit.expand, children: [
        hole,
        ValueListenableBuilder<bool>(
          valueListenable: _profileWaiting,
          builder: (_, waiting, __) => IgnorePointer(
            child: AnimatedOpacity(
              opacity: waiting ? 1 : 0,
              duration: _reduceMotion ? Duration.zero : const Duration(milliseconds: 240),
              child: const ColoredBox(color: C.bg),
            ),
          ),
        ),
      ]);
    }
    final img = _visibleImage;
    _paintedImage = img;
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: C.bg),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 600),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, if (current != null) current]),
          child: img == null
              ? const _BrandGlow(key: ValueKey('brand'))
              : CustomPaint(
                  key: ValueKey(img),
                  painter: _LivingPainter(img, _blobs[img] ?? [img, img, img], _clock),
                  child: const SizedBox.expand(),
                ),
        ),
        // Затемнение: снизу темнее, там плеер и навигация
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x40000000), Color(0x8C000000)],
            ),
          ),
        ),
      ]),
    );
  }
}

/// Пока ничего не играет: мягкое свечение фирменных цветов, как на ПК
class _BrandGlow extends StatelessWidget {
  const _BrandGlow({super.key});

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(-0.3, -0.6),
            radius: 1.3,
            colors: [Color(0xFF2A3266), Color(0xFF151A36), C.bg],
            stops: [0.0, 0.5, 1.0],
          ),
        ),
      );
}

class _LivingPainter extends CustomPainter {
  _LivingPainter(this.base, this.blobs, this.clock) : super(repaint: clock);
  final ui.Image base;
  final List<ui.Image> blobs;
  final ValueListenable<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final w = size.width, h = size.height;
    final m = math.max(w, h);
    final c = size.center(Offset.zero);
    // Картинки маленькие и только растягиваются: сглаживания low хватает, medium (с mip-уровнями) дороже
    final paint = Paint()..filterQuality = FilterQuality.low;

    void layer(ui.Image img, double rot, Offset off, double scale, double alpha) {
      canvas.save();
      canvas.translate(c.dx + off.dx, c.dy + off.dy);
      canvas.rotate(rot);
      final s = m * scale;
      paint.color = Color.fromRGBO(255, 255, 255, alpha);
      canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          Rect.fromCenter(center: Offset.zero, width: s, height: s), paint);
      canvas.restore();
    }

    double breathe(double speed, double phase) => 1 + 0.12 * math.sin(t * speed + phase);
    layer(base, t * 0.16, Offset(math.sin(t * 0.33) * w * 0.1, math.cos(t * 0.27) * h * 0.1), 2.0 * breathe(0.4, 0), 0.9);
    layer(blobs[0], -t * 0.27 + 1.3, Offset(math.sin(t * 0.45 + 1) * w * 0.38, math.sin(t * 0.9 + 2) * h * 0.3), 1.2 * breathe(0.55, 1), 0.8);
    layer(blobs[1], t * 0.35 + 2.6, Offset(math.cos(t * 0.38 + 3) * w * 0.4, math.sin(t * 0.76) * h * 0.34), 0.95 * breathe(0.7, 2), 0.75);
    layer(blobs[2], t * 0.22 + 4.1, Offset(math.sin(t * 0.31 + 4) * w * 0.3, math.cos(t * 0.62 + 1) * h * 0.36), 0.75 * breathe(0.5, 3), 0.7);
  }

  @override
  bool shouldRepaint(_LivingPainter old) => !identical(old.base, base) || !identical(old.blobs, blobs);
}

/// Прозрачная «дыра» до нативного фона: стирает то, что Flutter нарисовал под ней
class _Hole extends CustomPainter {
  const _Hole();

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Offset.zero & size, Paint()..blendMode = BlendMode.clear);

  @override
  bool shouldRepaint(_Hole old) => false;
}


/// Подложка страницы, которая растёт поверх другой (переход из плитки, лист): с нативным фоном
/// вырезает дыру до него, иначе — тёмная основа. Так нижняя страница не просвечивает сквозь верхнюю
class AmbientHole extends StatelessWidget {
  const AmbientHole({super.key});

  @override
  Widget build(BuildContext context) =>
      MobileAmbient.native ? const CustomPaint(painter: _Hole(), child: SizedBox.expand()) : const ColoredBox(color: C.bg);
}
