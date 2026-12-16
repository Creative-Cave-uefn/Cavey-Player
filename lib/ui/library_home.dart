import 'dart:math' show Random;

import 'package:flutter/material.dart';

import '../app.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/track_tags.dart';
import 'profile_view.dart';
import 'shell.dart';
import 'library_tabs.dart';
import 'collection_menu.dart';
import 'theme.dart';
import 'tracks_view.dart';
import 'web_views.dart';
import 'widgets.dart';
import 'library_home_sections.dart';

// «Медиатека» в духе Apple Music: сверху разделы (песни, альбомы, синглы и EP, исполнители, плейлисты…),
// каждый открывается своей страницей; ниже — полки «Недавно добавленное», «Часто слушаете», «Исполнители».

/// Альбом из 2–6 треков — EP, из одного — сингл. «Без альбома» в эти разделы не входит
bool isShortRelease(Album a) => a.title != 'Без альбома' && a.tracks.length < 7;

/// Полки главной страницы медиатеки. Пока идёт проверка диска, показываем прежний снимок: список не прыгает
/// от каждого найденного трека
class _Shelves {
  final List<Album> recent;
  final List<Album> heavy;
  final List<Artist> artists;
  final List<Album> short;
  final List<Album> listened, friends, rediscover, daily;
  _Shelves(this.recent, this.heavy, this.artists, this.short, this.listened, this.friends, this.rediscover, this.daily);
}

class LibraryHomePage extends StatefulWidget {
  final bool compact;
  const LibraryHomePage({super.key, required this.compact});

  @override
  State<LibraryHomePage> createState() => _LibraryHomePageState();
}

class _LibraryHomePageState extends State<LibraryHomePage> {
  _Shelves? _frozen;

  /// Список треков, по которому посчитаны полки: пока он тот же, полки не пересчитываются
  /// (ни от статусов друзей, ни от прослушиваний, которые приходят каждые несколько секунд)
  Object? _basis;
  String? _basisUser;
  bool _basisHistory = false;
  int? _basisDay;

  Future<void> _configureHome(AppServices app) async {
    final prefs = HomeSections.read(app.settings.view);
    final result = await showDialog<HomeSections>(context: context,
      builder: (_) => HomeSectionsDialog(initial: prefs));
    if (!mounted || result == null) return;
    result.write(app.settings.view);
    await app.lib.saveSettings();
    if (mounted) setState(() {});
  }

  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Слова запроса: каждое должно встретиться в названии, исполнителе или альбоме
  static List<String> _words(String q) => [for (final w in q.toLowerCase().split(RegExp(r'\s+'))) if (w.isNotEmpty) w];

  static bool _hasAll(String haystack, List<String> words) {
    final h = haystack.toLowerCase();
    return words.every(h.contains);
  }

  /// Результаты поиска по всей библиотеке: исполнители, альбомы и треки
  List<Widget> _results(BuildContext context, AppServices app, List<Track> tracks, List<Album> albums, List<Artist> artists, bool compact) {
    // С тегами («#рок #вечер») ищутся только треки: у исполнителей и альбомов тегов нет
    final tq = parseTagQuery(_query);
    final tagOk = tagFilterFor(app.lib.myTags, tq);
    final words = _words(tq.text);
    final foundArtists = tagOk != null ? <Artist>[] : artists.where((a) => _hasAll(a.name, words)).toList()
      ..sort((a, b) {
        final r = b.tracks.length.compareTo(a.tracks.length);
        return r != 0 ? r : a.key.compareTo(b.key);
      });
    final foundAlbums = (tagOk != null ? <Album>[] : albums.where((a) => _hasAll('${a.title} ${a.artist}', words)).toList())
      ..sort((a, b) {
        // Сначала те, у кого запрос в названии, потом по числу треков
        final ta = _hasAll(a.title, words) ? 0 : 1, tb = _hasAll(b.title, words) ? 0 : 1;
        if (ta != tb) return ta.compareTo(tb);
        final r = b.tracks.length.compareTo(a.tracks.length);
        return r != 0 ? r : a.key.compareTo(b.key);
      });
    final foundTracks = tracks.where((t) => (tagOk == null || tagOk(t)) && _hasAll('${t.title} ${t.artist} ${t.album}', words)).toList();
    if (foundArtists.isEmpty && foundAlbums.isEmpty && foundTracks.isEmpty) {
      return [
        const SizedBox(height: 40),
        Text('Ничего не нашлось по запросу «${_query.trim()}»', style: const TextStyle(color: C.muted, fontSize: 15)),
      ];
    }
    const maxTracks = 50;
    final shown = foundTracks.take(maxTracks).toList();
    final currentId = app.player.current?.id;
    return [
      if (foundArtists.isNotEmpty) ...[
        const SizedBox(height: 32),
        TileRow(storageId: 'home:search:artists', title: 'Исполнители', tileWidth: 140, height: 184, tiles: [for (final a in foundArtists.take(30)) _ArtistTile(a)]),
      ],
      if (foundAlbums.isNotEmpty) ...[
        const SizedBox(height: 28),
        TileRow(storageId: 'home:search:albums', title: 'Альбомы', tileWidth: 176, height: 236, tiles: [for (final a in foundAlbums.take(40)) _AlbumTile(a)]),
      ],
      if (shown.isNotEmpty) ...[
        const SizedBox(height: 28),
        Text('Треки · ${foundTracks.length}', style: display(20, weight: FontWeight.w700)),
        const SizedBox(height: 10),
        for (var i = 0; i < shown.length; i++)
          // Строка рассчитана на фиксированную высоту, как в списке «Все песни» (itemExtent: 58): без неё в ListView не рисуется
          SizedBox(
            key: ValueKey('hs:${shown[i].id}'),
            height: 58,
            child: TrackRow(
              track: shown[i],
              index: i,
              current: shown[i].id == currentId,
              playing: app.player.playing,
              compact: compact,
              cached: false,
              onPlay: () => app.player.playTracks(shown, i),
            ),
          ),
        if (foundTracks.length > maxTracks)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('Показаны первые $maxTracks. Уточните запрос, чтобы увидеть остальные.',
                style: const TextStyle(color: C.muted, fontSize: 13)),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([app.lib, app.social]),
      builder: (context, _) {
        final lib = app.lib;
        final tracks = lib.allTracks;
        // Пустая библиотека: подсказки, как добавить музыку, — те же, что на странице песен
        if (tracks.isEmpty) return AllTracksPage(compact: compact, title: 'Медиатека');
        final albums = lib.albums;
        final artists = lib.artists;
        final updating = lib.scan.running && _frozen != null;
        final pad = compact ? 20.0 : 36.0;
        final nav = NavScope.of(context);

        final now = DateTime.now();
        final seed = now.year * 1000 + now.difference(DateTime(now.year)).inDays;
        final me = app.social.members[lib.me];
        final hasHistory = me != null && (me.plays.isNotEmpty || me.totals.isNotEmpty);
        _Shelves compute() {
          final short = albums.where(isShortRelease).toList();
          // Недавно добавленное: альбомы по самому свежему треку
          final recentAlbums = <Album>[];
          final seen = <String>{};
          final byKey = {for (final a in albums) a.key: a};
          for (final t in lib.recent) {
            final a = lib.album(t.albumKey);
            if (a != null && seen.add(a.key)) recentAlbums.add(a);
            if (recentAlbums.length >= 18) break;
          }

          // Часто слушаете: мои прослушивания, по альбомам (с этой версии — только реально проигранные)
          final plays = <String, int>{};
          final last = <String, DateTime>{};
          final lifetime = <String, int>{};
          if (me != null) {
            String? albumFor(String id) {
              final t = lib.data.tracks[lib.data.resolve(id)];
              return t == null ? null : lib.album(t.albumKey)?.key;
            }
            me.totals.forEach((id, n) {
              final k = albumFor(id);
              if (k != null && n > 0) lifetime[k] = (lifetime[k] ?? 0) + n;
            });
            me.plays.forEach((date, day) {
              final stamp = DateTime.tryParse(date);
              day.forEach((id, n) {
                final k = albumFor(id);
                if (k == null || n <= 0) return;
                plays[k] = (plays[k] ?? 0) + n;
                if (stamp != null && (last[k] == null || stamp.isAfter(last[k]!))) last[k] = stamp;
              });
            });
          }
          final latestKeys = last.keys.toList()..sort((a,b) {
            final d = last[b]!.compareTo(last[a]!);
            if (d != 0) return d;
            final n = (plays[b] ?? 0).compareTo(plays[a] ?? 0);
            return n != 0 ? n : a.compareTo(b);
          });
          List<Album> fromKeys(Iterable<String> keys, int limit) =>
              [for (final k in keys) if (byKey[k] case final a?) a].take(limit).toList();
          final listened = fromKeys(latestKeys, 6);
          final old = latestKeys.where((k) => now.difference(last[k]!).inDays >= 30).toList()
            ..sort((a,b) => last[a]!.compareTo(last[b]!));
          final rediscover = fromKeys(old, 12);
          final friends = <Album>[];
          final friendSeen = <String>{};
          for (final t in lib.recent) {
            if (t.by.trim().isEmpty || lib.isMyAccount(t.by)) continue;
            final a = lib.album(t.albumKey);
            if (a != null && friendSeen.add(a.key)) friends.add(a);
            if (friends.length >= 12) break;
          }
          // Daily picks use observed history only; absence of history is not
          // evidence a track was never heard. Keep the title deliberately neutral.
          final dailyPool = albums.where((a) => !last.containsKey(a.key) && !lifetime.containsKey(a.key)).toList()
            ..sort((a,b) => a.key.compareTo(b.key))
            ..shuffle(Random(seed ^ 0x7143));
          final daily = dailyPool.take(12).toList();
          // Равные по числу прослушиваний идут по ключу: порядок не меняется от перерисовки к перерисовке
          int byPlays(String a, String b) {
            final r = plays[b]!.compareTo(plays[a]!);
            return r != 0 ? r : a.compareTo(b);
          }

          final heavy = [for (final k in (plays.keys.toList()..sort(byPlays))) if (byKey[k] case final a?) a]
              .take(18)
              .toList();
          final topArtists = List<Artist>.of(artists)
            ..sort((a, b) {
              final r = b.tracks.length.compareTo(a.tracks.length);
              return r != 0 ? r : a.key.compareTo(b.key);
            });
          // «Синглы и EP» перемешаны, но одинаково в течение суток: не мелькают при каждой перерисовке
          return _Shelves(recentAlbums, heavy, topArtists,
              short.length >= 3 ? (List<Album>.of(short)..shuffle(Random(seed))).take(18).toList() : const [],
              listened, friends, rediscover, daily);
        }

        // Считаем при первом показе и когда сменилась сама библиотека (после проверки диска)
        if (_frozen == null || (!updating && (!identical(_basis, tracks) || _basisUser != lib.me || _basisHistory != hasHistory || _basisDay != seed))) {
          _frozen = compute();
          _basis = tracks;
          _basisUser = lib.me;
          _basisHistory = hasHistory;
          _basisDay = seed;
        }
        final shelves = _frozen!;
        final prefs = HomeSections.read(app.settings.view);
        Widget? section(String id) {
          Widget? albumsRow(List<Album> list, {VoidCallback? more}) => list.isEmpty ? null : TileRow(
            storageId: 'home:$id', updating: updating, title: HomeSections.labels[id]!, onMore: more,
            tileWidth: 176, height: 236, tiles: [for (final a in list) _AlbumTile(a)],
          );
          return switch (id) {
            'listened' => shelves.listened.isEmpty ? null : _RecentListening(albums: shelves.listened),
            'recent' => albumsRow(shelves.recent, more: () => nav.go(const Nav('recent'))),
            'friends' => albumsRow(shelves.friends),
            'heavy' => albumsRow(shelves.heavy),
            'rediscover' => albumsRow(shelves.rediscover),
            'daily' => albumsRow(shelves.daily),
            'short' => albumsRow(shelves.short, more: () => nav.go(const Nav('albums', 'ep'))),
            'artists' => shelves.artists.isEmpty ? null : TileRow(storageId: 'home:artists', updating: updating,
              title: HomeSections.labels[id]!, onMore: () => nav.go(const Nav('artists')),
              tileWidth: 140, height: 184, tiles: [for (final a in shelves.artists.take(20)) _ArtistTile(a)]),
            _ => null,
          };
        }
        final sections = _query.trim().isEmpty ? [for (final id in prefs.order) if (!prefs.hidden.contains(id)) if (section(id) case final w?) KeyedSubtree(key: ValueKey('home:$id'), child: w)] : <Widget>[];

        return ListView(key: const PageStorageKey('library:home'), padding: EdgeInsets.fromLTRB(pad, pageTop(context), pad, 40), children: [
          // Внутри «Медиатеки» счётчики стоят под её заголовком (library_tabs.dart); своё место они нужны только без рамки
          if (!LibraryFrame.on(context)) ...[
            Text('Медиатека', style: display(36, weight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text(
              '${countTracks(tracks.length)} · ${albums.length} ${plural(albums.length, 'альбом', 'альбома', 'альбомов')} · '
              '${artists.length} ${plural(artists.length, 'исполнитель', 'исполнителя', 'исполнителей')}',
              style: const TextStyle(color: C.muted, fontSize: 15),
            ),
            const SizedBox(height: 18),
          ],
          // Поиск и кнопки в одной строке, у всех один центр по вертикали
          uniformControls(
            context,
            Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              RowSearchField(
                controller: _search,
                hint: app.lib.myTags.isEmpty ? 'Найти исполнителя, альбом или трек' : 'Найти исполнителя, альбом или трек · #тег',
                width: compact ? 300 : 400,
                tagSuggest: true,
                onChanged: (v) => setState(() => _query = v),
                onClear: () => setState(() {
                  _search.clear();
                  _query = '';
                }),
              ),
              ...libraryActions(context),
            ]),
          ),

          if (_query.trim().isNotEmpty)
            ..._results(context, app, tracks, albums, artists, compact)
          else ...[
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: Text('Для вас', style: display(20, weight: FontWeight.w700))),
              IconButton(tooltip: 'Обновить подборки', icon: const Icon(Icons.refresh_rounded),
                onPressed: updating ? null : () => setState(() => _frozen = null)),
              IconButton(tooltip: 'Настроить главную', icon: const Icon(Icons.tune_rounded),
                onPressed: () => _configureHome(app)),
            ]),
            if (sections.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 20),
              child: Text('Нет доступных секций. Выберите их в настройках главной.', style: TextStyle(color: C.muted))),
            for (final section in sections) ...[
              const SizedBox(height: 24),
              section,
            ],
          ],
        ]);
      },
    );
  }
}

/// Compact recent-history cards use real album metadata, not fake resume
/// positions. Playback and queue behavior are unchanged.
class _RecentListening extends StatelessWidget {
  const _RecentListening({required this.albums});
  final List<Album> albums;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Недавно слушали', style: display(20, weight: FontWeight.w700)),
    const SizedBox(height: 12),
    LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth >= 1000 ? 3 : box.maxWidth >= 600 ? 2 : 1;
      final width = (box.maxWidth - 10 * (cols - 1)) / cols;
      return Wrap(spacing: 10, runSpacing: 10, children: [
        for (final a in albums) SizedBox(width: width, child: Material(
          color: C.surface, borderRadius: BorderRadius.circular(10),
          child: InkWell(borderRadius: BorderRadius.circular(10),
            onTap: () => NavScope.of(context).go(Nav('album',a.key)),
            child: Padding(padding: const EdgeInsets.all(8), child: Row(children: [
              CoverImage(track: a.coverTrack, size: 52, radius: 7),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(a.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
              ])),
              const Icon(Icons.chevron_right_rounded, color: C.muted, size: 20),
            ])),
          ),
        )),
      ]);
    }),
  ]);
}

class _AlbumTile extends StatelessWidget {
  final Album a;
  const _AlbumTile(this.a);

  @override
  Widget build(BuildContext context) => TileInk(
        onTap: () => NavScope.of(context).go(Nav('album', a.key)),
        onPlay: () => Services.of(context).player.playTracks(a.tracks, 0, inOrder: true),
        onSecondaryTapUp: (d) => showCollectionMenu(context, d.globalPosition, album: a),
        child: LayoutBuilder(
          builder: (context, box) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 10),
            const SizedBox(height: 9),
            Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            const SizedBox(height: 2),
            Text(a.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
          ]),
        ),
      );
}

class _ArtistTile extends StatelessWidget {
  final Artist a;
  const _ArtistTile(this.a);

  @override
  Widget build(BuildContext context) {
    final lib = Services.of(context).lib;
    return ListenableBuilder(listenable: lib, builder: (context, _) => _tile(context, lib));
  }

  Widget _tile(BuildContext context, LibraryController lib) => TileInk(
        onTap: () => NavScope.of(context).go(Nav('artist', a.key)),
        onPlay: () {
          final app = Services.of(context);
          app.player.playTracks(topTracksOf(app, a), 0);
        },
        favorite: lib.isFavArtist(a.key),
        onFavorite: () => lib.toggleFavArtist(a.key),
        favoriteOnCircle: true,
        onSecondaryTapUp: (d) => showCollectionMenu(context, d.globalPosition, artist: a),
        child: LayoutBuilder(
          builder: (context, box) => Column(children: [
            ArtistPhoto(
              name: a.name,
              size: box.maxWidth,
              fallback: ClipOval(child: CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 0)),
            ),
            const SizedBox(height: 9),
            Text(a.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ]),
        ),
      );
}
