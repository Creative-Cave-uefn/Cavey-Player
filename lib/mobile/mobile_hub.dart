import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/library.dart';
import '../core/image_tools.dart' show compressImage, imageSizeNative, isGifBytes;
import '../core/deezer_catalog_link.dart';
import '../core/web_info.dart';
import 'mobile_catalog_import.dart';
import '../core/models.dart';
import '../core/track_tags.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_home.dart';
import 'mobile_kit.dart';
import 'mobile_pages.dart';
import 'mobile_social.dart' hide plural;
import 'mobile_system.dart';
import 'mobile_youtube_page.dart';
import 'mobile_library_filter.dart';
import 'mobile_design_logic.dart';
import '../core/wave.dart' show HomeMix;

part 'mobile_discovery.dart';

part 'mobile_library.dart';

// Главная и Медиатека в духе Apple Music: быстрые плитки, полки, список разделов, шторка «Добавить музыку»

/// Страница раскрывается из плитки, которой коснулись (если коснулись), иначе обычный переход
void openPage(BuildContext context, Widget page) => Navigator.of(context).push(zoomableRoute<void>(page));

void openTracksPage(BuildContext context, MobileServices s, String title, List<Track> tracks, {Track? cover, String? coverFile}) =>
    openPage(context, CollectionPage(services: s, title: title, tracks: tracks, cover: cover, coverFile: coverFile));

/// Страница плейлиста: живая (правки видны сразу), с мозаикой, «Изменить» и «Добавить треки»
void openPlaylist(BuildContext context, MobileServices s, Playlist p) {
  final tracks = s.library.playlistTracks(p.id);
  final art = playlistArt(s.library, p, tracks);
  openPage(context, CollectionPage(services: s, title: p.name, tracks: tracks, cover: art.track, coverFile: art.file, playlistId: p.id));
}

/// Правка плейлиста: название, порядок, удаление треков и самого плейлиста
Future<void> showPlaylistEditor(BuildContext context, MobileServices s, String id) =>
    Navigator.of(context).push(accountSheetRoute<void>(context, services: s, expanded: true, builder: (_) => PlaylistEditor(services: s, id: id)));

/// Добавление треков из медиатеки с поиском
Future<void> showAddTracks(BuildContext context, MobileServices s, String id) =>
    Navigator.of(context).push(accountSheetRoute<void>(context, services: s, expanded: true, builder: (_) => AddTracksSheet(services: s, id: id)));

/// Шапка листа: «Отмена» / заголовок / «Готово»
class _SheetBar extends StatelessWidget {
  const _SheetBar({required this.title, this.onDone, this.done = 'Готово'});
  final String title;
  final VoidCallback? onDone;
  final String done;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 56,
        child: Row(children: [
          const SizedBox(width: 6),
          TextButton(onPressed: () => Navigator.of(context).maybePop(), child: Text('Отмена', style: TextStyle(color: C.accent, fontSize: 16))),
          Expanded(child: Center(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(17)))),
          TextButton(
            onPressed: onDone ?? () => Navigator.of(context).maybePop(),
            child: Text(done, style: TextStyle(color: C.accent, fontSize: 16, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 6),
        ]),
      );
}

class PlaylistEditor extends StatefulWidget {
  const PlaylistEditor({super.key, required this.services, required this.id});
  final MobileServices services;
  final String id;
  @override
  State<PlaylistEditor> createState() => _PlaylistEditorState();
}

class _PlaylistEditorState extends State<PlaylistEditor> {
  late final TextEditingController _name = TextEditingController(text: widget.services.library.playlist(widget.id)?.name ?? '');
  // Порядок и удаления копим здесь и отдаём библиотеке по «Готово»: «Отмена» ничего не меняет
  late List<Track> _items = List.of(widget.services.library.playlistTracks(widget.id));
  final Set<String> _removed = {};
  Uint8List? _cover;
  bool _clearCover = false, _saving = false;
  late bool _public = widget.services.library.isPlaylistPublic(widget.id);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickCover() async {
    if (_saving) return;
    try {
      final path = await PhoneBridge.pickImage();
      if (path == null) return;
      final file = File(path);
      final raw = await file.readAsBytes();
      try { await file.delete(); } catch (_) {}
      if (raw.length > 10 * 1024 * 1024 || await imageSizeNative(raw) == null) throw const FormatException('Выберите изображение до 10 МБ');
      final b = isGifBytes(raw) ? raw : await compressImage(raw, maxSide: 1200);
      if (mounted) setState(() { _cover = b; _clearCover = false; _error = null; });
    } catch (e) { if (mounted) setState(() => _error = 'Не удалось прочитать обложку'); }
  }

  Future<void> _save() async {
    if (_saving) return;
    final s = widget.services;
    final lib = s.library;
    final p = lib.playlist(widget.id);
    if (p == null || (p.by.isNotEmpty && p.by != lib.me)) return;
    final hub = s.settings.hubId;
    final owner = lib.me;
    setState(() { _saving = true; _error = null; });
    try {
      String? coverId;
      final bytes = _cover;
      if (bytes != null) {
        final ext = isGifBytes(bytes) ? 'gif' : bytes.length > 8 && bytes[0] == 137 && bytes[1] == 80 ? 'png' : 'jpg';
        coverId = await lib.uploadCover(bytes, ext);
        await s.covers.seed(coverId, bytes);
      } else if (_clearCover) { coverId = ''; }
      if (!mounted || hub != s.settings.hubId || owner != lib.me || lib.playlist(p.id) == null) return;
      if (coverId != null) lib.setPlaylistCover(p.id, coverId);
      if (_public != lib.isPlaylistPublic(p.id)) lib.setPlaylistPublic(p.id, _public);
      final existing = lib.playlistTracks(p.id).map((t) => t.id).toSet();
      final added = _items.where((t) => !existing.contains(t.id)).map((t) => t.id).toList();
      if (added.isNotEmpty) lib.addToPlaylist(p.id, added);
      final name = _name.text.trim();
    if (name.isNotEmpty && name != p.name) lib.renamePlaylist(p.id, name);
    for (final r in _removed) {
      lib.removeFromPlaylist(p.id, r);
    }
    // Перестановки: идём по новому порядку и ставим каждый трек за предыдущим, если он стоит не там
    final before = [for (final t in lib.playlistTracks(p.id)) t.id];
    final want = [for (final t in _items) t.id];
    if (before.join('|') != want.join('|')) {
      String? after;
      for (final tid in want) {
        lib.movePlaylistItem(p.id, tid, after);
        after = tid;
      }
    }
      HapticFeedback.lightImpact();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось сохранить плейлист');
    } finally { if (mounted) setState(() => _saving = false); }
  }

  Future<void> _delete() async {
    final lib = widget.services.library;
    final p = lib.playlist(widget.id);
    if (p == null) return;
    if (!await confirm(context, 'Удалить плейлист?', '«${p.name}» пропадёт у всех, кто его видит. Сами треки останутся в медиатеке.')) return;
    lib.deletePlaylist(p.id);
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    // Страница плейлиста под листом больше не нужна
    if (nav.canPop()) nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final p = s.library.playlist(widget.id);
    final mine = p != null && (p.by.isEmpty || p.by == s.library.me);
    return Material(
      color: Colors.transparent,
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          _SheetBar(title: 'Плейлист', done: _saving ? 'Сохранение…' : 'Готово', onDone: () { if (!_saving) unawaited(_save()); }),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Row(children: [
              if (p != null) InkWell(onTap: _saving ? null : _pickCover, child: Stack(children: [
                if (_cover != null) ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(_cover!, width: 72, height: 72, fit: BoxFit.cover))
                else PlaylistArt(services: s, playlist: p, size: 72, radius: 10, tracks: _items),
                const Positioned(right: 0, bottom: 0, child: Icon(Icons.edit_rounded, color: Colors.white)),
              ])),
              const SizedBox(width: 14),
              Expanded(
                child: TextField(
                  controller: _name,
                  maxLength: 60,
                  style: display(20),
                  decoration: const InputDecoration(hintText: 'Название', counterText: '', border: InputBorder.none),
                ),
              ),
            ]),
          ),
          if (p != null)
            KitGroup(children: [
              KitToggleRow(
                leading: const KitIconTile(Icons.public_rounded, color: Color(0xFF2E9E6A)),
                title: 'Виден всем в библиотеке',
                value: _public,
                onChanged: (on) { if (!_saving) setState(() => _public = on); },
              ),
            ]),
          if (_cover != null || (s.library.playlistCover(widget.id) ?? '').isNotEmpty) TextButton(onPressed: _saving ? null : () => setState(() { _cover = null; _clearCover = true; }), child: const Text('Сбросить обложку')),
          if (_error != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(_error!, style: const TextStyle(color: C.danger))),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: KitPillButton(icon: Icons.add_rounded, label: 'Добавить треки', onTap: _saving ? null : () async {
            final picked = await Navigator.of(context).push(accountSheetRoute<List<String>>(context, services: s, expanded: true,
              builder: (_) => AddTracksSheet(services: s, id: widget.id, staged: _items.map((t) => t.id).toSet())));
            if (!mounted || picked == null) return;
            setState(() {
              final known = _items.map((t) => t.id).toSet();
              for (final id in picked) {
                final t = s.library.data.tracks[id];
                if (t != null && known.add(id)) { _items.add(t); _removed.remove(id); }
              }
            });
          })),
          Expanded(
            child: _items.isEmpty
                ? const KitEmpty(icon: Icons.queue_music_rounded, title: 'Треков нет')
                : ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.only(bottom: 20),
                    itemCount: _items.length,
                    onReorder: (from, to) {
                      HapticFeedback.selectionClick();
                      setState(() {
                        final t = _items.removeAt(from);
                        _items.insert(to > from ? to - 1 : to, t);
                      });
                    },
                    proxyDecorator: (child, _, __) => Material(color: const Color(0xFF2A2A34), elevation: 8, child: child),
                    footer: mine
                        ? Padding(
                            padding: const EdgeInsets.only(top: 20),
                            child: KitGroup(children: [KitRow(title: 'Удалить плейлист', danger: true, onTap: _delete, chevron: false)]),
                          )
                        : null,
                    itemBuilder: (_, i) {
                      final t = _items[i];
                      return Padding(
                        key: ValueKey(t.id),
                        padding: const EdgeInsets.fromLTRB(6, 2, 8, 2),
                        child: Row(children: [
                          IconButton(
                            tooltip: 'Убрать',
                            icon: const Icon(Icons.remove_circle_rounded, color: C.danger),
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _removed.add(t.id);
                                _items = [..._items]..removeAt(i);
                              });
                            },
                          ),
                          TrackCover(services: s, track: t, size: 42, radius: 6),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                              Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: C.muted)),
                            ]),
                          ),
                          ReorderableDragStartListener(
                            index: i,
                            child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.drag_handle_rounded, color: C.faint)),
                          ),
                        ]),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}

class AddTracksSheet extends StatefulWidget {
  const AddTracksSheet({super.key, required this.services, required this.id, this.staged});
  final Set<String>? staged;
  final MobileServices services;
  final String id;
  @override
  State<AddTracksSheet> createState() => _AddTracksSheetState();
}

class _AddTracksSheetState extends State<AddTracksSheet> {
  final _q = TextEditingController();
  final Set<String> _picked = {};
  String _query = '';

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _done() {
    if (widget.staged != null) { Navigator.of(context).pop(_picked.toList()); return; }
    if (_picked.isNotEmpty) {
      widget.services.library.addToPlaylist(widget.id, _picked.toList());
      HapticFeedback.lightImpact();
    }
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final lib = s.library;
    final inList = widget.staged ?? {for (final t in lib.playlistTracks(widget.id)) t.id};
    final q = _query.trim().toLowerCase();
    final all = lib.allTracks;
    final found = q.isEmpty
        ? all
        : all.where((t) => t.title.toLowerCase().contains(q) || t.displayArtist.toLowerCase().contains(q) || t.album.toLowerCase().contains(q)).toList();
    return Material(
      color: Colors.transparent,
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          _SheetBar(title: 'Добавить треки', done: _picked.isEmpty ? 'Готово' : 'Добавить ${_picked.length}', onDone: _done),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _q,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'Название, исполнитель или альбом',
                prefixIcon: const Icon(Icons.search_rounded, color: C.muted),
                filled: true,
                fillColor: const Color(0x3D767680),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
          Expanded(
            child: found.isEmpty
                ? const KitEmpty(icon: Icons.search_off_rounded, title: 'Ничего не нашлось')
                : ListView.builder(
                    cacheExtent: kCoverLookahead,
                    itemCount: found.length,
                    itemBuilder: (_, i) {
                      final t = found[i];
                      final already = inList.contains(t.id);
                      final on = _picked.contains(t.id);
                      return InkWell(
                        onTap: already
                            ? null
                            : () {
                                HapticFeedback.selectionClick();
                                setState(() => on ? _picked.remove(t.id) : _picked.add(t.id));
                              },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
                          child: Row(children: [
                            TrackCover(services: s, track: t, size: 44, radius: 6),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: already ? C.faint : C.text)),
                                Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: C.muted)),
                              ]),
                            ),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 160),
                              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                              child: Icon(
                                already ? Icons.check_rounded : (on ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded),
                                key: ValueKey('$already$on'),
                                color: already ? C.faint : (on ? C.accent : C.muted),
                              ),
                            ),
                          ]),
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}

/// Альбомы, которые недавно слушал я: по дням, самые свежие первыми
List<Album> recentlyPlayedAlbums(MobileServices s, {int limit = 12}) {
  final lib = s.library;
  final me = s.social.members[lib.me];
  final out = <Album>[];
  final seen = <String>{};
  if (me != null) {
    final days = me.plays.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final d in days) {
      final day = me.plays[d]!;
      final ids = day.keys.toList()..sort((a, b) => day[b]!.compareTo(day[a]!));
      for (final id in ids) {
        final t = lib.data.tracks[lib.data.resolve(id)];
        final a = t == null ? null : lib.albumOf(t);
        if (a != null && seen.add(a.key)) out.add(a);
        if (out.length >= limit) return out;
      }
    }
  }
  return out;
}

/// Недавно добавленные альбомы
List<Album> recentlyAddedAlbums(MobileServices s, {int? limit = 24, int? days = 90}) {
  final lib = s.library;
  final out = <Album>[];
  final seen = <String>{};
  final cutoff = days == null ? null : DateTime.now().subtract(Duration(days: days));
  for (final t in lib.recentAll) {
    final date = DateTime.tryParse(t.added.isNotEmpty ? t.added : t.modified);
    if (cutoff != null && date != null && date.isBefore(cutoff)) continue;
    final a = lib.albumOf(t);
    if (a != null && seen.add(a.key)) out.add(a);
    if (limit != null && out.length >= limit) break;
  }
  return out;
}

/// Mobile favorites are newest first; legacy likes use the existing date fallback.
final _likedSnapshots = Expando<({int revision, String? owner, String? hub, List<Track> tracks})>();
List<Track> mobileLikedTracks(LibraryController lib) {
  final old = _likedSnapshots[lib];
  final hub = lib.settings.hubId;
  if (old != null && old.revision == lib.revision && old.owner == lib.me && old.hub == hub) return old.tracks;
  final tracks = lib.liked;
  final dates = {for (final t in tracks) t.id: lib.likedAtOf(t)};
  tracks.sort((a, b) { final n = dates[b.id]!.compareTo(dates[a.id]!); return n == 0 ? a.id.compareTo(b.id) : n; });
  final sorted = List<Track>.unmodifiable(tracks);
  _likedSnapshots[lib] = (revision: lib.revision, owner: lib.me, hub: hub, tracks: sorted);
  return sorted;
}

String _songs(int n) => '$n ${plural(n, 'песня', 'песни', 'песен')}';

/// Шапка вкладки: крупный заголовок, справа кнопки и аватар (профиль и настройки)
class HubHeader extends StatelessWidget {
  const HubHeader({super.key, required this.services, required this.title, required this.onProfile, this.actions = const []});
  final MobileServices services;
  final String title;
  final VoidCallback onProfile;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final me = services.library.me ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 6),
      child: Row(children: [
        Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(32, weight: FontWeight.w700))),
        ...actions,
        const SizedBox(width: 8),
        Semantics(
          button: true,
          label: 'Профиль и настройки',
          child: GestureDetector(
            onTap: onProfile,
            child: Badge(
              isLabelVisible: services.updater.available != null,
              smallSize: 10,
              backgroundColor: C.accent,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0x47FFFFFF), width: 2)),
                child: ClipOval(child: me.isEmpty ? const Icon(Icons.person_rounded, color: C.muted) : MobileAvatar(services: services, email: me, size: 36)),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Круглая кнопка в шапке (44 px — удобно попадать пальцем)
class HeaderButton extends StatelessWidget {
  const HeaderButton({super.key, required this.icon, required this.tooltip, required this.onTap, this.accent = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Material(
          color: accent ? C.accent : const Color(0x1FFFFFFF),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTapDown: (_) => markZoom(context, radius: 22),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Tooltip(
              message: tooltip,
              child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 24, color: accent ? C.accentInk : C.text)),
            ),
          ),
        ),
      );
}

class ShelfTitle extends StatelessWidget {
  const ShelfTitle(this.title, {super.key, this.onMore});
  final String title;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 12, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(child: Text(title, style: display(20, weight: FontWeight.w700))),
          if (onMore != null)
            TextButton(
              onPressed: onMore,
              style: TextButton.styleFrom(foregroundColor: C.accent, minimumSize: const Size(44, 36)),
              child: const Text('Все', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
        ]),
      );
}

/// Обложка альбома на полке: 140 px, название и исполнитель
class ShelfAlbum extends StatelessWidget {
  const ShelfAlbum({super.key, required this.services, required this.album, this.size = 140});
  final MobileServices services;
  final Album album;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTapDown: (_) => markZoom(context, cover: size, track: album.coverTrack, services: services),
          onTap: () => openTracksPage(context, services, album.title, album.tracks, cover: album.coverTrack),
          onLongPress: () {
            HapticFeedback.mediumImpact();
            playTracks(context, services, album.tracks, 0);
          },
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TrackCover(services: services, track: album.coverTrack, size: size, radius: 12, animate: true),
            const SizedBox(height: 8),
            Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            Text(album.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: C.muted)),
          ]),
        ),
      );
}

Widget albumShelf(MobileServices s, List<Album> albums, {double size = 140}) => SizedBox(
      height: size + 50,
      child: ListView.separated(
        cacheExtent: kShelfLookahead,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: albums.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (_, i) => ShelfAlbum(services: s, album: albums[i], size: size),
      ),
    );

String _recentPlaylistKey(MobileServices s) => 'mobile.recentPlaylists.${s.settings.hubId}.${s.library.me}';

List<String> _recentPlaylistIds(MobileServices s) {
  try {
    final raw = jsonDecode(s.settings.viewOf(_recentPlaylistKey(s), '[]'));
    return raw is List ? raw.whereType<String>().take(12).toList() : [];
  } catch (_) { return []; }
}

void rememberHomePlaylist(MobileServices s, String id) {
  final ids = [id, ..._recentPlaylistIds(s).where((p) => p != id)].take(12).toList();
  s.settings.view[_recentPlaylistKey(s)] = jsonEncode(ids);
  unawaited(s.library.saveSettings().catchError((Object _) {}));
}

Widget continueShelf(MobileServices s, List<Album> albums, List<Playlist> playlists) => SizedBox(
  height: 190,
  child: ListView.separated(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
    itemCount: playlists.length + albums.length, separatorBuilder: (_, __) => const SizedBox(width: 14),
    itemBuilder: (context, i) {
      if (i >= playlists.length) return ShelfAlbum(services: s, album: albums[i - playlists.length]);
      final p = playlists[i];
      final tracks = s.library.playlistTracks(p.id);
      final art = playlistArt(s.library, p, tracks);
      return SizedBox(width: 140, child: InkWell(borderRadius: BorderRadius.circular(12),
        onTapDown: (_) => markZoom(context, cover: 140, track: art.track, file: art.file, services: s),
        onTap: () => openPlaylist(context, s, p),
        onLongPress: () { if (tracks.isNotEmpty) { rememberHomePlaylist(s, p.id); playTracks(context, s, tracks, 0); } },
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PlaylistArt(services: s, playlist: p, tracks: tracks, size: 140, radius: 12),
          const SizedBox(height: 8),
          Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          Text('Плейлист · ${_songs(tracks.length)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: C.muted)),
        ]),
      ));
    }),
);

/// Быстрая плитка: картинка слева, название справа
class QuickTile extends StatelessWidget {
  const QuickTile({super.key, required this.title, required this.leading, required this.onTap, this.onLongPress, this.coverTrack, this.coverFile, this.services});

  /// Обложка, которая перелетит на страницу (плейлист, альбом)
  final Track? coverTrack;
  final String? coverFile;
  final MobileServices? services;
  final String title;
  final Widget leading;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0x17FFFFFF),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTapDown: (_) => markZoom(context, radius: 10, cover: 56, track: coverTrack, file: coverFile, services: services),
          onTap: onTap,
          onLongPress: onLongPress,
          child: SizedBox(
            height: 56,
            child: Row(children: [
              SizedBox(width: 56, height: 56, child: leading),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.2)),
              ),
              const SizedBox(width: 8),
            ]),
          ),
        ),
      );
}

Widget _iconSquare(IconData icon, Color bg, Color fg) => ColoredBox(color: bg, child: Center(child: Icon(icon, color: fg, size: 26)));

// ───────────────────────────── Главная ─────────────────────────────

class HomeTab extends StatefulWidget {
  const HomeTab({super.key, required this.services, required this.onProfile, required this.onTab, required this.onToast, required this.onRefresh});
  final MobileServices services;
  final VoidCallback onProfile;
  final void Function(int tab) onTab;
  final void Function(String) onToast;
  final Future<void> Function() onRefresh;
  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  MobileServices get services => widget.services;
  String get _pinsKey => 'mobile.homePins.${services.settings.hubId}.${services.library.me}';
  List<String> get _pins {
    try {
      final raw = jsonDecode(services.settings.viewOf(_pinsKey, '[]'));
      return raw is List ? raw.whereType<String>().take(6).toList() : [];
    } catch (_) { return []; }
  }

  Future<void> _pickTile(int slot, {Playlist? playlist}) async {
    final s = services;
    final key = _pinsKey;
    final picked = await Navigator.of(context).push(accountSheetRoute<String>(context, services: s, builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .7),
      child: ListView(shrinkWrap: true, children: [
        const KitSection('Быстрая плитка'),
        if (playlist != null) ListTile(leading: const Icon(Icons.play_arrow_rounded), title: const Text('Слушать'), onTap: () => Navigator.pop(context, ':play')),
        ListTile(leading: const Icon(Icons.auto_awesome_rounded), title: const Text('Автоматический выбор'), onTap: () => Navigator.pop(context, ':auto')),
        for (final p in s.library.visiblePlaylists) ListTile(
          title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(_songs(s.library.playlistTracks(p.id).length)),
          onTap: () => Navigator.pop(context, p.id)),
      ]),
    )));
    if (!mounted || picked == null || key != _pinsKey) return;
    if (picked == ':play' && playlist != null) {
      final tracks = s.library.playlistTracks(playlist.id);
      if (tracks.isNotEmpty) { rememberHomePlaylist(s, playlist.id); playTracks(context, s, tracks, 0); }
      return;
    }
    final saved = _pins;
    final pins = List<String>.generate(6, (i) => i < saved.length ? saved[i] : '');
    if (picked != ':auto') {
      for (var i = 0; i < pins.length; i++) { if (pins[i] == picked) pins[i] = ''; }
    }
    pins[slot] = picked == ':auto' ? '' : picked;
    s.settings.view[key] = jsonEncode(pins);
    await s.library.saveSettings();
    if (mounted) setState(() {});
  }

  String _greeting() {
    final h = DateTime.now().hour;
    final word = h < 5 ? 'Доброй ночи' : (h < 12 ? 'Доброе утро' : (h < 18 ? 'Добрый день' : 'Добрый вечер'));
    return word;
  }

  @override
  Widget build(BuildContext context) {
    final s = services;
    final lib = s.library;
    final played = recentlyPlayedAlbums(s);
    final recent = recentlyAddedAlbums(s);
    final added = recent.length < 12 ? recentlyAddedAlbums(s, days: null) : recent;
    final me = lib.me ?? '';
    final myLists = [for (final p in lib.visiblePlaylists) if (p.by == me) p];
    final otherLists = [for (final p in lib.visiblePlaylists) if (p.by != me) p];
    final lists = [...myLists, ...otherLists];
    final plays = <String, int>{};
    final member = s.social.members[lib.me];
    if (member != null) {
      for (final day in member.plays.values) {
        day.forEach((id, n) { final k = lib.data.resolve(id); plays[k] = (plays[k] ?? 0) + n; });
      }
    }
    final scores = {for (final p in lists) p.id: lib.playlistTracks(p.id).fold<int>(0, (v, t) => v + (plays[t.id] ?? 0))};
    lists.sort((a, b) { final n = (scores[b.id] ?? 0).compareTo(scores[a.id] ?? 0); return n == 0 ? b.createdAt.compareTo(a.createdAt) : n; });
    final byId = {for (final p in lists) p.id: p};
    final recentLists = [for (final id in _recentPlaylistIds(s)) if (byId[id] case final p?) p];
    final slots = homePlaylistSlots(lists.map((p) => p.id).toList(), _pins).map((id) => byId[id]).toList();

    // Две постоянные плитки и шесть настраиваемых плейлистов.
    final tiles = <Widget>[
      QuickTile(
        title: 'Любимое',
        leading: _iconSquare(Icons.favorite_rounded, const Color(0xFFB3261E), Colors.white),
        onTap: () => openPage(context, LikedTracksPage(services: s)),
        onLongPress: () => playTracks(context, s, mobileLikedTracks(lib), 0),
      ),
      QuickTile(
        title: 'Моя волна',
        leading: _iconSquare(Icons.waves_rounded, C.accent, C.accentInk),
        onTap: () {
          HapticFeedback.selectionClick();
          unawaited(s.wave.start());
        },
      ),
    ];
    for (var i = 0; i < slots.length; i++) {
      final slot = i;
      final p = slots[slot];
      if (p == null) {
        tiles.add(QuickTile(title: 'Добавить плейлист', leading: _iconSquare(Icons.add_rounded, C.surface, C.muted),
          onTap: () => _pickTile(slot), onLongPress: () => _pickTile(slot)));
        continue;
      }
      final tracks = lib.playlistTracks(p.id);
      final art = playlistArt(lib, p, tracks);
      tiles.add(QuickTile(title: p.name,
        leading: art.track == null ? _iconSquare(Icons.queue_music_rounded, C.surface, C.muted)
          : PlaylistArt(services: s, playlist: p, tracks: tracks, size: 56, radius: 0),
        coverTrack: art.track, coverFile: art.file, services: s,
        onTap: () => openPlaylist(context, s, p),
        onLongPress: () => _pickTile(slot, playlist: p)));
    }

    return CaveyRefresh(
      onRefresh: widget.onRefresh,
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), cacheExtent: kCoverLookahead, padding: const EdgeInsets.only(bottom: 24), children: [
        HubHeader(services: s, title: _greeting(), onProfile: widget.onProfile, actions: [
          HeaderButton(icon: Icons.add_rounded, tooltip: 'Добавить музыку', accent: true, onTap: () => showAddMusic(context, s)),
        ]),
        if (s.updater.available != null) UpdateBanner(updater: s.updater, onToast: widget.onToast),
        HandoffCard(services: s),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: GridView(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              mainAxisExtent: 56,
            ),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            children: tiles,
          ),
        ),
        if (played.isNotEmpty || recentLists.isNotEmpty) ...[
          const ShelfTitle('Слушаем дальше?'),
          continueShelf(s, played, recentLists),
        ],
        if (added.isNotEmpty) ...[
          ShelfTitle('Недавно добавленное', onMore: () => openPage(context, AlbumsPage(services: s, recent: true))),
          albumShelf(s, added),
        ],
        HomeDiscovery(services: s),
        if (lib.allTracks.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Column(children: [
              Icon(Icons.library_music_outlined, size: 44, color: C.faint),
              SizedBox(height: 10),
              Text('Пока нет треков', style: TextStyle(color: C.muted)),
              Text('Потяните вниз, чтобы обновить', style: TextStyle(color: C.faint, fontSize: 13)),
            ]),
          ),
      ]),
    );
  }
}

// ───────────────────────────── Медиатека ─────────────────────────────

class LibraryHub extends StatelessWidget {
  const LibraryHub({super.key, required this.services, required this.onProfile, required this.onRefresh});
  final MobileServices services;
  final VoidCallback onProfile;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final s = services;
    final lib = s.library;
    final me = lib.me ?? '';
    final uploads = me.isEmpty ? 0 : lib.allTracks.where((t) => t.by == me).length;
    final offline = s.settings.offlineTracks.length;
    final added = recentlyAddedAlbums(s, limit: 8);
    Widget row(IconData icon, String label, String count, Widget page) => InkWell(
          onTap: () => openPage(context, page),
          child: Container(
            height: 52,
            padding: const EdgeInsets.only(right: 16),
            margin: const EdgeInsets.only(left: 20),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x1AFFFFFF)))),
            child: Row(children: [
              Icon(icon, size: 24, color: C.accent),
              const SizedBox(width: 16),
              Expanded(child: Text(label, style: const TextStyle(fontSize: 17))),
              Text(count, style: const TextStyle(fontSize: 14, color: C.muted)),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right_rounded, size: 22, color: Color(0x8CFFFFFF)),
            ]),
          ),
        );
    return CaveyRefresh(
      onRefresh: onRefresh,
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), cacheExtent: kCoverLookahead, padding: const EdgeInsets.only(bottom: 24), children: [
        HubHeader(services: s, title: 'Медиатека', onProfile: onProfile, actions: [
          HeaderButton(icon: Icons.add_rounded, tooltip: 'Добавить музыку', accent: true, onTap: () => showAddMusic(context, s)),
        ]),
        const SizedBox(height: 6),
        if (lib.allTracks.isEmpty) _EmptyLibrary(services: s),
        row(Icons.queue_music_rounded, 'Плейлисты', '${lib.visiblePlaylists.length}', PlaylistsPage(services: s)),
        row(Icons.mic_external_on_rounded, 'Исполнители', '${lib.artists.length}', ArtistsPage(services: s)),
        row(Icons.album_rounded, 'Альбомы', '${lib.albums.length}', AlbumsPage(services: s)),
        row(Icons.music_note_rounded, 'Песни', '${lib.allTracks.length}', SongsPage(services: s)),
        row(Icons.favorite_rounded, 'Любимое', '${lib.liked.length}', LikedTracksPage(services: s)),
        row(Icons.download_done_rounded, 'Скачано на телефон', offline == 0 ? '' : '$offline · ${formatBytes(s.cache.offlineBytes)}',
            DownloadedPage(services: s)),
        if (me.isNotEmpty) row(Icons.cloud_upload_rounded, 'Мои загрузки', '$uploads', UploadsPage(services: s)),
        if (added.isNotEmpty) ...[
          ShelfTitle('Недавно добавленное', onMore: () => openPage(context, AlbumsPage(services: s, recent: true))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15),
            child: LayoutBuilder(builder: (context, box) => GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2, crossAxisSpacing: 8, mainAxisSpacing: 8,
                mainAxisExtent: (box.maxWidth - 8) / 2 + 56 * MediaQuery.textScalerOf(context).scale(1)),
              itemCount: added.length,
              itemBuilder: (_, i) => AlbumCard(
                  services: s,
                  album: added[i],
                  onTap: () => openTracksPage(context, s, added[i].title, added[i].tracks, cover: added[i].coverTrack)),
            )),
          ),
        ],
      ]),
    );
  }
}

// ───────────────────────────── разделы медиатеки ─────────────────────────────

class AlbumsPage extends StatelessWidget {
  const AlbumsPage({super.key, required this.services, this.recent = false});
  final MobileServices services;
  final bool recent;

  @override
  Widget build(BuildContext context) {
    final s = services;
    return SubPage(
      services: s,
      title: recent ? 'Недавно добавленное' : 'Альбомы',
      child: AnimatedBuilder(
        animation: s.library,
        builder: (context, _) {
          final albums = recent ? recentlyAddedAlbums(s, limit: null, days: null) : s.library.albums;
          return GridView.builder(
            cacheExtent: kCoverLookahead,
            padding: const EdgeInsets.fromLTRB(15, 8, 15, 24),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 200, mainAxisExtent: 200 + 56 * MediaQuery.textScalerOf(context).scale(1), crossAxisSpacing: 8, mainAxisSpacing: 8),
            itemCount: albums.length,
            itemBuilder: (_, i) => AlbumCard(
                services: s, album: albums[i], onTap: () => openTracksPage(context, s, albums[i].title, albums[i].tracks, cover: albums[i].coverTrack)),
          );
        },
      ),
    );
  }
}

class ArtistsPage extends StatelessWidget {
  const ArtistsPage({super.key, required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) {
    final s = services;
    return SubPage(
      services: s,
      title: 'Исполнители',
      child: AnimatedBuilder(
        animation: s.library,
        builder: (context, _) {
          final artists = s.library.artists;
          return ListView.builder(
            padding: const EdgeInsets.only(bottom: 24),
            cacheExtent: kCoverLookahead,
            itemExtent: 72,
            itemCount: artists.length,
            itemBuilder: (_, i) {
              final a = artists[i];
              return ListTile(
                leading: TrackCover(services: s, track: a.coverTrack, size: 52, radius: 26),
                title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${a.albums} ${plural(a.albums, 'альбом', 'альбома', 'альбомов')} · ${_songs(a.tracks.length)}',
                    style: const TextStyle(color: C.muted, fontSize: 13)),
                trailing: const Icon(Icons.chevron_right_rounded, color: Color(0x80FFFFFF)),
                onTap: () => openArtistPage(context, s, a),
              );
            },
          );
        },
      ),
    );
  }
}

class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({super.key, required this.services});
  final MobileServices services;
  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends State<PlaylistsPage> {
  /// 0 — все, 1 — мои, 2 — общие
  int filter = 0;

  Future<void> _create() async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.panel,
        title: const Text('Новый плейлист'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(hintText: 'Название')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(d, ctl.text.trim()), child: Text('Создать', style: TextStyle(color: C.accent))),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) widget.services.library.createPlaylist(name);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return SubPage(
      services: s,
      title: 'Плейлисты',
      actions: [IconButton(tooltip: 'Новый плейлист', onPressed: _create, icon: Icon(Icons.add_rounded, color: C.accent))],
      child: AnimatedBuilder(
        animation: s.library,
        builder: (context, _) {
          final lib = s.library;
          final me = lib.me ?? '';
          final lists = [for (final p in lib.visiblePlaylists) if (filter == 0 || (filter == 1 ? p.by == me : p.by != me)) p];
          return ListView(cacheExtent: kCoverLookahead, padding: const EdgeInsets.only(bottom: 24), children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Все')),
                  ButtonSegment(value: 1, label: Text('Мои')),
                  ButtonSegment(value: 2, label: Text('Общие')),
                ],
                selected: {filter},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() => filter = v.first),
              ),
            ),
            if (lists.isEmpty) const Padding(padding: EdgeInsets.all(30), child: Center(child: Text('Плейлистов пока нет', style: TextStyle(color: C.muted)))),
            for (final p in lists) _playlistRow(context, s, p),
          ]);
        },
      ),
    );
  }

  Widget _playlistRow(BuildContext context, MobileServices s, Playlist p) {
    final lib = s.library;
    final tracks = lib.playlistTracks(p.id);
    final art = playlistArt(lib, p, tracks);
    final owner = p.by == (lib.me ?? '') ? 'мой' : lib.firstNameOf(p.by);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: art.track == null
          ? Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: const Color(0x1FFFFFFF), borderRadius: BorderRadius.circular(9)),
              child: const Icon(Icons.queue_music_rounded, color: Color(0x99FFFFFF)))
          : PlaylistArt(services: s, playlist: p, tracks: tracks, size: 52, radius: 9),
      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${_songs(tracks.length)} · $owner', style: const TextStyle(fontSize: 13, color: C.muted)),
      trailing: const Icon(Icons.chevron_right_rounded, color: Color(0x80FFFFFF)),
      onTap: () => openPlaylist(context, s, p),
    );
  }
}

class LikedTracksPage extends StatelessWidget {
  const LikedTracksPage({super.key, required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: services.library,
        builder: (context, _) => CollectionPage(services: services, title: 'Любимое', tracks: mobileLikedTracks(services.library)),
      );
}

class UploadsPage extends StatelessWidget {
  const UploadsPage({super.key, required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: services.library,
        builder: (context, _) => CollectionPage(services: services, title: 'Мои загрузки', tracks: uploadedBy(services, services.library.me ?? '')),
      );
}

class DownloadedPage extends StatelessWidget {
  const DownloadedPage({super.key, required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) {
    final s = services;
    return SubPage(
      services: s,
      title: 'Скачано',
      actions: [IconButton(tooltip: 'Очередь загрузок', icon: const Icon(Icons.list_alt_rounded), onPressed: () => showAddMusic(context, s, initialQueue: true))],
      child: AnimatedBuilder(
        animation: Listenable.merge([s.cache, s.library]),
        builder: (context, _) {
          final cache = s.cache;
          final ids = s.settings.offlineTracks;
          final tracks = s.library.allTracks.where((t) => ids.contains(t.id)).toList();
          final ready = tracks.where((t) => cache.has(t.id)).length;
          final auto = s.settings.viewOf('mobile.autoLiked', '0') == '1';
          return CustomScrollView(slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: _StorageBar(services: s, ready: ready, total: tracks.length),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Glass(
                  radius: 16,
                  color: C.surface,
                  child: Column(children: [
                    SwitchListTile(
                      value: auto,
                      activeColor: C.accentInk,
                      activeTrackColor: C.accent,
                      title: const Text('Скачивать любимое', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Песни с сердечком сразу сохраняются на телефон', style: TextStyle(color: C.muted, fontSize: 13)),
                      onChanged: (on) async {
                        HapticFeedback.selectionClick();
                        s.settings.view['mobile.autoLiked'] = on ? '1' : '0';
                        await s.library.saveSettings();
                        if (on) {
                          final missing = [for (final t in s.library.liked) if (!cache.isTrackOffline(t.id)) t.id];
                          if (missing.isNotEmpty) await cache.setTracksOffline(missing, true);
                        }
                      },
                    ),
                    if (tracks.isNotEmpty) ...[
                      const Divider(height: 1, indent: 16, color: Color(0x14FFFFFF)),
                      ListTile(
                        title: Text('Убрать все загрузки', style: TextStyle(color: C.danger, fontWeight: FontWeight.w600)),
                        onTap: () async {
                          final ok = await confirm(context, 'Убрать все загрузки?', 'Треки останутся в общей библиотеке и в кэше, пока хватает места.');
                          if (ok) await cache.setTracksOffline(List.of(ids), false);
                        },
                      ),
                    ],
                  ]),
                ),
              ),
            ),
            if (tracks.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(32, 24, 32, 120),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.download_rounded, size: 44, color: C.faint),
                    SizedBox(height: 12),
                    Text('Пока ничего не скачано', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    SizedBox(height: 6),
                    Text('Нажмите «Скачать» у альбома, плейлиста или трека — он будет играть без интернета',
                        textAlign: TextAlign.center, style: TextStyle(color: C.muted, height: 1.35)),
                  ]),
                ),
              )
            else
              SliverList.builder(
                itemCount: tracks.length,
                itemBuilder: (_, i) => TrackTile(
                  services: s,
                  track: tracks[i],
                  onTap: () => playTracks(context, s, tracks, i),
                  onToast: (m) => toast(context, m),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 140)),
          ]);
        },
      ),
    );
  }
}

/// Полоса памяти: скачанное вручную, кэш прослушанного и сколько ещё можно занять кэшем
class _StorageBar extends StatelessWidget {
  const _StorageBar({required this.services, required this.ready, required this.total});
  final MobileServices services;
  final int ready;
  final int total;

  @override
  Widget build(BuildContext context) {
    final cache = services.cache;
    final manual = cache.offlineBytes;
    final auto = math.max(0, cache.sizeBytes - manual);
    final room = math.max(0, cache.limitBytes - auto);
    final all = math.max(1, manual + auto + room);
    Widget seg(int bytes, Color c) => bytes <= 0 ? const SizedBox.shrink() : Expanded(flex: math.max(1, (bytes * 1000 / all).round()), child: ColoredBox(color: c));
    Widget key(Color c, String label, int bytes) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text('$label ${formatBytes(bytes)}', style: const TextStyle(color: C.muted, fontSize: 13)),
        ]);
    const cacheColor = Color(0xFF5FD3B4);
    return Glass(
      radius: 16,
      color: C.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            total == 0 ? 'На телефоне' : '$ready из $total ${plural(total, 'песни', 'песен', 'песен')} на телефоне',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          if (cache.pending > 0) ...[
            const SizedBox(height: 2),
            Text('Качается ещё ${cache.pending}', style: TextStyle(color: C.accent, fontSize: 13)),
          ],
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: SizedBox(
              height: 10,
              child: ColoredBox(
                color: const Color(0x1AFFFFFF),
                child: Row(children: [seg(manual, C.accent), seg(auto, cacheColor), seg(room, Colors.transparent)]),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 14, runSpacing: 6, children: [
            key(C.accent, 'Скачано', manual),
            key(cacheColor, 'Кэш', auto),
            key(const Color(0x33FFFFFF), 'Свободно в кэше', room),
          ]),
        ]),
      ),
    );
  }
}

// ───────────────────────────── Добавить музыку ─────────────────────────────

/// Шторка «Добавить музыку»: файлы с телефона на Диск и поиск в источниках.
/// [link] и [files] приходят из «Поделиться» в другом приложении
Future<void> showAddMusic(BuildContext context, MobileServices s, {String? link, List<String>? files, WebTrack? catalogTrack, bool? initialDeezer, bool initialQueue = false}) =>
    // Всегда выезжает снизу; источник касания не влияет на переход.
    Navigator.of(context).push(accountSheetRoute<void>(context, services: s, expanded: true, builder: (_) => AddMusicSheet(services: s, link: link, files: files, catalogTrack: catalogTrack, initialDeezer: initialDeezer, initialQueue: initialQueue)));

class AddMusicSheet extends StatefulWidget {
  const AddMusicSheet({super.key, required this.services, this.link, this.files, this.catalogTrack, this.initialDeezer, this.initialQueue = false});
  final MobileServices services;
  final String? link;
  final List<String>? files;
  final WebTrack? catalogTrack;
  final bool? initialDeezer;
  final bool initialQueue;
  @override
  State<AddMusicSheet> createState() => _AddMusicSheetState();
}

class _AddMusicSheetState extends State<AddMusicSheet> {
  String? _folder;
  String? _error;
  bool _preparingCatalog = false;
  late bool _filesMode = widget.catalogTrack != null || (widget.files?.isNotEmpty ?? false);
  late bool _deezer = widget.initialDeezer ?? (widget.link?.isNotEmpty == true ? DeezerCatalogLink.parse(firstLink(widget.link!) ?? widget.link!) != null : lastDownloadDeezer(s));

  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final sources = s.library.data.sources;
    final saved = s.settings.viewOf('mobile.uploadFolder', '');
    _folder = sources.any((x) => x.id == saved) ? saved : (sources.isEmpty ? null : sources.first.id);
    final f = widget.files;
    if (f != null && f.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _upload(f));
  }

  Future<void> _pick() async {
    if (_preparingCatalog || s.library.upload.running) return;
    final catalog = widget.catalogTrack;
    if (catalog == null) {
      HapticFeedback.selectionClick();
      final paths = await PhoneBridge.pickAudio();
      if (paths.isEmpty || !mounted) return;
      await _upload(paths);
      return;
    }
    final folder = _folder;
    if (folder == null) {
      setState(() => _error = 'В библиотеке нет папки для загрузки');
      return;
    }
    final hub = s.settings.hubId;
    setState(() { _preparingCatalog = true; _error = null; });
    List<String> selected = [];
    String? prepared;
    try {
      selected = await PhoneBridge.pickAudio();
      if (selected.isEmpty || !mounted) return;
      if (selected.length != 1) throw const FormatException('Выберите один MP3 или FLAC для этой записи');
      prepared = await MobileCatalogImport.prepare(selected.single, catalog);
      if (!mounted) return;
      if (hub != s.settings.hubId || folder != _folder ||
          !s.library.data.sources.any((item) => item.id == folder) || s.library.upload.running) {
        throw const FormatException('Папка или состояние библиотеки изменились. Повторите импорт.');
      }
      await s.library.uploadFiles([prepared], folder);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось подготовить локальный аудиофайл.');
    } finally {
      // Only delete the private picker copies and our prepared output.
      for (final path in {...selected, if (prepared != null) prepared}) {
        try { await File(path).delete(); } catch (_) {}
      }
      if (mounted) setState(() => _preparingCatalog = false);
    }
  }

  Future<void> _upload(List<String> paths) async {
    final folder = _folder;
    if (folder == null) {
      setState(() => _error = 'В библиотеке нет папки, куда можно загрузить');
      return;
    }
    setState(() => _error = null);
    await s.library.uploadFiles(paths, folder);
    unawaited(PhoneBridge.cleanup());
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: s.library,
    builder: (context, _) {
      final sources = s.library.data.sources;
      final up = s.library.upload;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('Добавить музыку', style: display(22, weight: FontWeight.w700))),
            KitRoundButton(icon: Icons.close_rounded, tooltip: 'Закрыть', onTap: () => Navigator.pop(context)),
          ]),
          const SizedBox(height: 8),
          if (widget.catalogTrack == null) KitSegmented<int>(values: const [0, 1, 2], labels: const ['Deezer', 'YouTube', 'Файлы'], value: _filesMode ? 2 : _deezer ? 0 : 1, onChanged: (v) => setState(() { _filesMode = v == 2; if (!_filesMode) _deezer = v == 0; })),
          const SizedBox(height: 12),
          Expanded(child: IndexedStack(index: _filesMode ? 1 : 0, children: [
            if (widget.catalogTrack == null) MobileDownloadPanel(services: s, initialInput: firstLink(widget.link ?? '') ?? widget.link ?? '',
              initialFolder: _folder, initialQueue: widget.initialQueue,
              initialDeezer: _deezer,
              bounded: true, controlledSource: true) else const SizedBox.shrink(),
            ListView(children: [
              if (widget.catalogTrack != null) ...[
                ListTile(contentPadding: EdgeInsets.zero, leading: NetImage(url: widget.catalogTrack!.cover, size: 56),
                  title: Text(widget.catalogTrack!.title), subtitle: Text(widget.catalogTrack!.artist)),
                const Text('Выберите собственную запись. Теги будут записаны в копию, не в исходный файл.', style: TextStyle(color: C.muted)),
              ],
              DropdownButtonFormField<String>(isExpanded: true,
                value: sources.any((f) => f.id == _folder) ? _folder : null,
                decoration: const InputDecoration(labelText: 'Папка библиотеки'),
                items: [for (final f in sources) DropdownMenuItem(value: f.id, child: Text(f.name.isEmpty ? 'Без названия' : f.name, overflow: TextOverflow.ellipsis))],
                onChanged: up.running || _preparingCatalog ? null : (v) {
                  setState(() => _folder = v);
                  if (v != null) { s.settings.view['mobile.uploadFolder'] = v; unawaited(s.library.saveSettings()); }
                }),
              const SizedBox(height: 12),
              KitPillButton(icon: Icons.upload_rounded, label: _preparingCatalog ? 'Подготовка аудио…' : 'Выбрать файлы', filled: true,
                onTap: up.running || _preparingCatalog || _folder == null ? null : _pick),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: C.danger))),
              if (up.running) ...[
                const SizedBox(height: 16),
                _progress(up.current.isEmpty ? 'Загрузка на Диск' : up.current, '${up.done + up.skipped + up.failed + up.deferred + 1} из ${up.total}', up.fileProgress),
                const SizedBox(height: 8),
                const Text('Можно закрыть шторку, пока работает Cavey.', style: TextStyle(color: C.muted)),
              ],
            ]),
          ])),
        ]),
      );
    },
  );

  Widget _card({required Widget child, VoidCallback? onTap}) => Material(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.all(14), child: child)),
      );

  Widget _badge(IconData icon, {bool filled = false}) => Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(color: filled ? C.accent : C.accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
        child: Icon(icon, color: filled ? C.accentInk : C.accent),
      );

  Widget _progress(String title, String right, double value, {bool failed = false}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: failed ? C.danger : C.text))),
          if (right.isNotEmpty) Text(right, style: const TextStyle(fontSize: 13, color: C.muted)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(value: value.clamp(0.0, 1.0), minHeight: 4, color: C.accent, backgroundColor: const Color(0x2EFFFFFF)),
        ),
      ]);
}

/// Файлы из «Поделиться» сразу уходят в загрузку (с выбором папки в шторке)
bool isAudioPath(String p) => RegExp(r'\.(mp3|flac|ogg|oga|opus|m4a|mp4|aac|wav|webm|weba|mka|wma|aiff?|ape|wv)$', caseSensitive: false).hasMatch(p);

/// Есть ли файл (на случай, если временную копию уже убрали)
bool fileExists(String p) {
  try {
    return File(p).existsSync();
  } catch (_) {
    return false;
  }
}


/// Пустая Медиатека: что здесь будет и как это сделать — одна главная кнопка и Волна друзей
class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.services});
  final MobileServices services;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(20, 8, 20, 14),
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
        decoration: BoxDecoration(color: const Color(0xFF1C1C1E), borderRadius: BorderRadius.circular(20)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Здесь будет твоя музыка', style: display(22, weight: FontWeight.w700)),
          const SizedBox(height: 10),
          const Text('Загрузи треки с телефона или вставь ссылку. Всё, что загружено с компьютера под этим аккаунтом, появится само.',
              style: TextStyle(fontSize: 15, height: 1.45, color: Color(0xBFEBEBF5))),
          const SizedBox(height: 16),
          Builder(
            builder: (b) => FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: C.accent, foregroundColor: C.accentInk, minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
              onPressed: () {
                markZoom(b, radius: 12);
                showAddMusic(context, services);
              },
              icon: const Icon(Icons.add_rounded),
              label: const Text('Добавить музыку', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ),
        ]),
      );
}
