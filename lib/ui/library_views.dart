import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../app.dart';
import '../core/library.dart';
import '../core/deezer_art.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/tags.dart';
import 'cover_picker.dart';
import 'batch_deezer.dart';
import 'list_filter.dart';
import 'shell.dart';
import 'library_tabs.dart';
import 'suggest_field.dart';
import 'collection_menu.dart';
import 'device_export_ui.dart';
import 'share_dialog.dart';
import 'theme.dart';
import 'tracks_view.dart';
import 'uploader_filter.dart';
import 'web_views.dart';
import 'profile_view.dart';
import 'widgets.dart';
import 'glass_popup.dart';

// ---------- исполнители ----------

class ArtistsPage extends StatefulWidget {
  final bool compact;
  const ArtistsPage({super.key, required this.compact});

  @override
  State<ArtistsPage> createState() => _ArtistsPageState();
}

class _ArtistsPageState extends State<ArtistsPage> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  String _query = '';

  @override
  void initState() {
    super.initState();
    searchRequests.addListener(_focusSearch);
  }

  @override
  void dispose() {
    searchRequests.removeListener(_focusSearch);
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _focusSearch() {
    if (!mounted) return;
    _focus.requestFocus();
    _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    final pad = widget.compact ? 20.0 : 36.0;
    return ListenableBuilder(
      listenable: app.lib,
      builder: (context, _) {
        final every = app.lib.artists;
        final q = foldText(_query.trim());
        // «Кто загрузил»: исполнители, у которых есть треки выбранных людей
        final by = loadUploaderFilter(app.settings, 'artists');
        final mineOnly = loadMineFilter(app.settings, 'artists');
        final all = by.isEmpty && !mineOnly
            ? every
            : [
                for (final a in every)
                  if (a.tracks.any((t) => passesUploaders(by, t.by) && (!mineOnly || app.lib.isMyAccount(t.by)))) a
              ];
        final ls = ListSort.read(app.settings, 'artists', legacyDesc: app.settings.artistsDesc);
        final desc = ls.desc;
        final firstAt = ls.mode == 'first' ? {for (final a in all) a.key: firstUpload(a.tracks)} : const <String, String>{};
        final list = q.isEmpty ? List<Artist>.of(all) : all.where((a) => foldText(a.name).contains(q)).toList();
        int cmp(Artist a, Artist b) {
          final ua = a.name == 'Неизвестный исполнитель';
          final ub = b.name == 'Неизвестный исполнитель';
          if (ua != ub) return ua ? 1 : -1; // «неизвестный» всегда внизу
          final byName = sortKey(a.name).compareTo(sortKey(b.name));
          final r = switch (ls.mode) {
            'first' => (firstAt[a.key] ?? '').compareTo(firstAt[b.key] ?? ''),
            'count' => a.tracks.length.compareTo(b.tracks.length),
            _ => byName,
          };
          if (r != 0) return desc ? -r : r;
          return byName != 0 ? byName : a.key.compareTo(b.key);
        }

        list.sort(cmp);
        // Любимые исполнители — вверху, над остальными
        final favs = [for (final a in list) if (app.lib.isFavArtist(a.key)) a];
        final rest = [for (final a in list) if (!app.lib.isFavArtist(a.key)) a];
        final prefs = ViewPrefs(app.settings, 'artists', defaultGrid: false, listDef: 64, listMin: 48, listMax: 96, gridDef: 160);
        final rows = <Object>[
          if (favs.isNotEmpty) 'Любимые',
          if (favs.isNotEmpty) favs,
          if (favs.isNotEmpty && rest.isNotEmpty) 'Все исполнители',
          if (rest.isNotEmpty) rest,
        ];
        return CustomScrollView(key: const PageStorageKey('library:artists'), slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, pageTop(context), pad, 18),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (!LibraryFrame.on(context))
                  Text('Исполнители', style: display(36, weight: FontWeight.w700)),
                if (every.isNotEmpty) ...[
                  // В «Медиатеке» заголовка и подписи нет: сразу ряд с поиском на одном отступе от вкладок
                  if (!LibraryFrame.on(context)) ...[
                    const SizedBox(height: 10),
                    Text(
                      q.isEmpty && by.isEmpty && !mineOnly
                          ? '${all.length} ${plural(all.length, 'исполнитель', 'исполнителя', 'исполнителей')}'
                          : 'Найдено ${list.length} из ${every.length}',
                      style: const TextStyle(color: C.muted, fontSize: 15),
                    ),
                    const SizedBox(height: 18),
                  ],
                  SearchSortBar(
                    controller: _search,
                    focusNode: _focus,
                    hint: 'Найти исполнителя',
                    desc: desc,
                    mode: ls.mode,
                    onMode: (m) {
                      if (m == ls.mode) return;
                      ListSort(m, ListSort.defaultDesc(m)).write(app.settings, 'artists');
                      app.lib.saveSettings();
                      setState(() {});
                    },
                    onChanged: (v) => setState(() => _query = v),
                    onToggleSort: () {
                      ListSort(ls.mode, !desc).write(app.settings, 'artists');
                      app.lib.saveSettings();
                      setState(() {});
                    },
                    filter: UploaderFilterButton(
                      people: uploadersOf(every.expand((a) => a.tracks)),
                      chosen: by,
                      onChanged: (v) {
                        saveUploaderFilter(app, 'artists', v);
                        setState(() {});
                      },
                    ),
                    mine: ToggleOutlineButton(
                      icon: Icons.person_outline_rounded,
                      label: 'Мои загрузки',
                      on: mineOnly,
                      onPressed: () {
                        saveMineFilter(app, 'artists', !mineOnly);
                        setState(() {});
                      },
                    ),
                    trailing: ViewControls(prefs: prefs, onChanged: () => setState(() {})),
                  ),
                ],
              ]),
            ),
          ),
          if (every.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.mic_none_rounded,
                title: 'Исполнителей пока нет',
                text: 'Они появятся, когда в библиотеке будут треки.',
              ),
            ),
          if (every.isNotEmpty && list.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: pad, vertical: 12),
                child: Text(q.isEmpty ? 'Среди выбранных людей исполнителей нет' : 'Ничего не нашлось по запросу «$_query»', style: const TextStyle(color: C.muted)),
              ),
            ),
          for (final row in rows)
            if (row is String)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(pad, 14, pad, 6),
                  child: Text(row, style: const TextStyle(color: C.muted, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              )
            else
              _artistsSliver(context, app, row as List<Artist>, prefs, pad),
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ]);
      },
    );
  }
}


/// Исполнители сеткой (круглое фото, имя под ним) или списком; сердечко кладёт в «Любимые»
Widget _artistsSliver(BuildContext context, AppServices app, List<Artist> items, ViewPrefs prefs, double pad) {
  Widget heart(Artist a, {double size = 20}) {
    final fav = app.lib.isFavArtist(a.key);
    return IconButton(
      tooltip: fav ? 'Убрать из любимых исполнителей' : 'В любимые исполнители',
      onPressed: () => app.lib.toggleFavArtist(a.key),
      icon: Icon(fav ? Icons.favorite_rounded : Icons.favorite_border_rounded, size: size, color: fav ? C.accent : C.faint),
    );
  }

  if (prefs.grid) {
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      sliver: AdaptiveGridSliver(
        tile: prefs.size,
        extra: 62,
        count: items.length,
        builder: (context, i) {
          final a = items[i];
          return TileInk(
            onTap: () => NavScope.of(context).go(Nav('artist', a.key)),
            onPlay: () {
              final app = Services.of(context);
              app.player.playTracks(topTracksOf(app, a), 0);
            },
            onSecondaryTapUp: (d) => showCollectionMenu(context, d.globalPosition, artist: a),
            child: LayoutBuilder(
              builder: (context, box) => Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
                Stack(children: [
                  ArtistPhoto(name: a.name, size: box.maxWidth, fallback: ClipOval(child: CoverImage(track: a.coverTrack, size: box.maxWidth, radius: 0))),
                  Positioned(
                    right: 2,
                    top: 2,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), shape: BoxShape.circle),
                      child: SizedBox.square(dimension: 34, child: heart(a, size: 18)),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                Text(a.name,
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                const SizedBox(height: 3),
                Text(countTracks(a.tracks.length),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
              ]),
            ),
          );
        },
      ),
    );
  }
  return SliverPadding(
    padding: EdgeInsets.symmetric(horizontal: pad - 12),
    sliver: SliverFixedExtentList(
      itemExtent: prefs.size,
      delegate: SliverChildBuilderDelegate(
        (context, i) {
          final a = items[i];
          return InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => NavScope.of(context).go(Nav('artist', a.key)),
            onSecondaryTapUp: (d) => showCollectionMenu(context, d.globalPosition, artist: a),
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Row(children: [
                ArtistPhoto(name: a.name, size: prefs.size - 20, fallback: ClipOval(child: CoverImage(track: a.coverTrack, size: prefs.size - 20, radius: 0))),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                ),
                Text(
                  '${countTracks(a.tracks.length)}, ${a.albums} ${plural(a.albums, 'альбом', 'альбома', 'альбомов')}',
                  style: const TextStyle(color: C.muted, fontSize: 13),
                ),
                heart(a),
              ]),
            ),
          );
        },
        childCount: items.length,
      ),
    ),
  );
}

class ArtistPage extends StatelessWidget {
  final String artistKey;
  final bool compact;
  const ArtistPage({super.key, required this.artistKey, required this.compact});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.lib,
      builder: (context, _) {
        final a = app.lib.artist(artistKey);
        if (a == null) {
          return const EmptyState(icon: Icons.mic_none_rounded, title: 'Исполнитель пропал', text: 'Его треки удалили из библиотеки.');
        }
        return TracksPage(
          title: a.name,
          subtitle: '${countTracks(a.tracks.length)}, ${a.albums} ${plural(a.albums, 'альбом', 'альбома', 'альбомов')}',
          tracks: a.tracks,
          cover: a.coverTrack,
          compact: compact,
          actions: [
            GlassMenuButton<String>(
              tooltip: 'Ещё',
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: (v) {
                if (v == 'fav') app.lib.toggleFavArtist(a.key);
                if (v == 'share') showShareSubjectDialog(context, collectionShareSubject(artist: a));
                if (v == 'export') exportToDevice(context, List<Track>.of(a.tracks), folderName: a.name, numbered: false);
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'fav', child: Text(app.lib.isFavArtist(a.key) ? 'Убрать из любимых исполнителей' : 'В любимые исполнители')),
                const PopupMenuItem(value: 'share', child: Text('Поделиться…')),
                const PopupMenuItem(value: 'export', child: Text('Скачать на устройство')),
              ],
            ),
          ],
          empty: const SizedBox.shrink(),
        );
      },
    );
  }
}

// ---------- недавно добавленные ----------

class RecentPage extends StatelessWidget {
  final bool compact;
  const RecentPage({super.key, required this.compact});

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.lib,
      builder: (context, _) {
        final tracks = app.lib.recent;
        return TracksPage(
          title: 'Недавно добавленные',
          tracks: tracks,
          compact: compact,
          // Поиск в одном ряду с «Слушать» и «Вперемешку», как на вкладке «Все песни»
          searchInBanner: true,
          actions: libraryActions(context),
          mineFilter: true,
          empty: const EmptyState(
            icon: Icons.schedule_rounded,
            title: 'Пока пусто',
            text: 'Здесь будут треки, которые недавно появились в папках с музыкой.',
          ),
        );
      },
    );
  }
}

// ---------- дубликаты ----------

class DuplicatesPage extends StatefulWidget {
  const DuplicatesPage({super.key});
  @override
  State<DuplicatesPage> createState() => _DuplicatesPageState();
}

class _DuplicatesPageState extends State<DuplicatesPage> {
  /// Какую копию оставить в каждой группе (ключ — id первой копии группы)
  final Map<String, String> _keep = {};

  String _keepOf(List<Track> g) {
    final chosen = _keep[g.first.id];
    if (chosen != null && g.any((t) => t.id == chosen)) return chosen;
    return LibraryController.bestOf(g).id;
  }

  Future<void> _merge(List<List<Track>> groups) async {
    final app = Services.of(context);
    final lib = app.lib;
    var copies = 0;
    final others = <String>{};
    for (final g in groups) {
      final keep = _keepOf(g);
      for (final t in g) {
        if (t.id == keep) continue;
        copies++;
        if (t.by.isNotEmpty && !lib.isMyAccount(t.by)) others.add(lib.firstNameOf(t.by));
      }
    }
    final ok = await confirm(
      context,
      title: groups.length == 1 ? 'Объединить и удалить копии?' : 'Объединить ${groups.length} групп и удалить копии?',
      text: 'Останется выбранная копия: лайки всех друзей, места в плейлистах и прослушивания перейдут на неё. '
          'Остальные копии ($copies) удалятся с Google Диска безвозвратно, у всех.'
          '${others.isEmpty ? '' : '\n\nЧужие файлы (${others.join(', ')}): из библиотеки они пропадут сразу, а с Диска '
              'их удалит загрузивший, когда откроет Cavey. Причина «Дубликат» и оставшаяся копия будут показаны ему.'}',
      action: 'Удалить копии',
    );
    if (!ok) return;
    for (final g in groups) {
      final keep = g.firstWhere((t) => t.id == _keepOf(g));
      lib.mergeAndDelete(keep, g);
    }
    lib.messages.add('Объединено, лишних копий удалено: $copies');
  }

  @override
  Widget build(BuildContext context) {
    final app = Services.of(context);
    return ListenableBuilder(
      listenable: app.lib,
      builder: (context, _) {
        final lib = app.lib;
        final groups = lib.duplicates;
        final merged = [
          for (final e in lib.data.merged.entries)
            if (lib.data.tracks[e.key] != null && lib.data.hidden.contains(e.key)) e.key
        ];
        String folder(Track t) => lib.data.sources.where((s) => s.id == t.source).map((s) => s.name).firstOrNull ?? 'папке';
        int inPlaylists(Track t) => lib.data.playlists.where((p) => p.items.contains(t.id)).length;
        return ListView(padding: const EdgeInsets.fromLTRB(36, 34, 36, 40), children: [
          Text('Дубликаты', style: display(36, weight: FontWeight.w700)),
          const SizedBox(height: 10),
          const Text(
            'Одна и та же песня в нескольких копиях. Выберите, какую оставить, и объедините: лайки и плейлисты '
            'перейдут на неё, а лишние копии удалятся с Диска. Одинаковые файлы в разных папках объединяются сами. '
            'Песни, которые уже есть в библиотеке, загрузчик и загрузка с компьютера пропускают.',
            style: TextStyle(color: C.muted, fontSize: 15, height: 1.5),
          ),
          const SizedBox(height: 18),
          if (groups.isEmpty)
            const Text('Дубликатов не нашлось.', style: TextStyle(color: C.muted))
          else
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: () => _merge(groups),
                icon: const Icon(Icons.merge_rounded, size: 18),
                label: Text('Объединить все (${groups.length})'),
              ),
            ),
          for (final g in groups) ...[
            Padding(
              padding: const EdgeInsets.only(top: 22, bottom: 6),
              child: Row(children: [
                Expanded(
                  child: Text('${g.first.displayArtist} — ${g.first.title}',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                ),
                TextButton.icon(
                  onPressed: () => _merge([g]),
                  icon: const Icon(Icons.merge_rounded, size: 18),
                  label: const Text('Объединить'),
                ),
              ]),
            ),
            for (final t in g)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.divider))),
                child: Row(children: [
                  Radio<String>(
                    value: t.id,
                    groupValue: _keepOf(g),
                    onChanged: (v) => setState(() => _keep[g.first.id] = v!),
                  ),
                  CoverImage(track: t, size: 36, radius: 4),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        '${t.displayAlbum}${t.id == _keepOf(g) ? '  · останется' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: t.id == _keepOf(g) ? C.accent : C.text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          '${(t.size / (1024 * 1024)).toStringAsFixed(1)} МБ',
                          'в «${folder(t)}»',
                          if ((lib.data.likes[t.id]?.length ?? 0) > 0) 'лайков: ${lib.data.likes[t.id]!.length}',
                          if (inPlaylists(t) > 0) 'в плейлистах: ${inPlaylists(t)}',
                        ].join(', '),
                        style: const TextStyle(color: C.faint, fontSize: 12),
                      ),
                    ]),
                  ),
                  FriendTag(t.by),
                  const SizedBox(width: 12),
                  TextButton(onPressed: () => app.player.playTracks([t], 0), child: const Text('Послушать')),
                ]),
              ),
          ],
          if (merged.isNotEmpty) ...[
            const SizedBox(height: 36),
            Text('Объединённые копии: ${merged.length}', style: display(17)),
            const SizedBox(height: 6),
            const Text('Скрыты из библиотеки, их лайки и плейлисты перешли на оставшуюся копию. '
                'Раньше копии только скрывались — их можно удалить с Диска.',
                style: TextStyle(color: C.faint, fontSize: 13)),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: C.danger),
                onPressed: () async {
                  final ok = await confirm(context,
                      title: 'Удалить скрытые копии с Диска?',
                      text: 'Копии (${merged.length}) удалятся с Google Диска безвозвратно. Свои — сразу, чужие — когда '
                          'загрузивший откроет Cavey. Лайки и плейлисты уже на оставшихся копиях.',
                      action: 'Удалить');
                  if (ok) lib.messages.add('Удаляю копии: ${lib.deleteMergedCopies()}');
                },
                icon: const Icon(Icons.delete_forever_rounded, size: 18),
                label: Text('Удалить с Диска (${merged.length})'),
              ),
            ),
            const SizedBox(height: 8),
            for (final id in merged.take(200))
              Builder(builder: (context) {
                final t = lib.data.tracks[id]!;
                final into = lib.data.tracks[lib.data.resolve(id)];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                        '${t.displayArtist} — ${t.title}  ·  ${(t.size / (1024 * 1024)).toStringAsFixed(1)} МБ в «${folder(t)}»'
                        '${into == null ? '' : '  →  ${(into.size / (1024 * 1024)).toStringAsFixed(1)} МБ в «${folder(into)}»'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: C.muted, fontSize: 13),
                      ),
                    ),
                    TextButton(onPressed: () => lib.unmergeTrack(id), child: const Text('Вернуть отдельно')),
                  ]),
                );
              }),
          ],
          if (lib.data.hidden.length > merged.length) ...[
            const SizedBox(height: 32),
            Text('Скрытые треки: ${lib.data.hidden.length - merged.length}', style: const TextStyle(color: C.muted)),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () {
                  for (final id in List.of(lib.data.hidden)) {
                    if (!lib.data.merged.containsKey(id)) lib.hideTrack(id, false);
                  }
                },
                child: const Text('Вернуть все скрытые'),
              ),
            ),
          ],
        ]);
      },
    );
  }
}

// ---------- загрузка ----------

const _audioExtensions = ['mp3', 'flac', 'ogg', 'oga', 'opus', 'm4a', 'mp4', 'aac', 'wav', 'webm', 'weba', 'mka', 'wma', 'aif', 'aiff', 'ape', 'wv'];

/// Кнопка «Загрузить»: выбор файлов на компьютере
Future<void> pickAndUpload(BuildContext context) async {
  final files = await openFiles(acceptedTypeGroups: [
    const XTypeGroup(label: 'Музыка', extensions: _audioExtensions),
  ]);
  if (files.isEmpty || !context.mounted) return;
  await uploadPaths(context, [for (final f in files) f.path]);
}

/// Загружает файлы и папки (их содержимое) в выбранную папку библиотеки
Future<void> uploadPaths(BuildContext context, List<String> paths) async {
  final app = Services.of(context);
  final lib = app.lib;
  final all = <String>[];
  for (final p in paths) {
    if (FileSystemEntity.isDirectorySync(p)) {
      try {
        for (final e in Directory(p).listSync(recursive: true)) {
          if (e is File) all.add(e.path);
        }
      } catch (_) {}
    } else {
      all.add(p);
    }
  }
  final audio = all.where((p) => audioExt.hasMatch(p)).toList();
  if (audio.isEmpty) {
    lib.messages.add('Среди этих файлов нет музыки');
    return;
  }
  final sources = lib.data.sources;
  if (sources.isEmpty) {
    lib.messages.add('Сначала добавьте папку с музыкой');
    return;
  }
  String? target = sources.length == 1 ? sources.first.id : null;
  if (target == null) {
    target = await showGlassDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Куда загрузить ${countTracks(audio.length)}?', style: display(18)),
        children: [
          for (final s in sources)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s.id),
              child: Row(children: [
                Icon(Icons.folder_rounded, color: friendColor(s.addedBy), size: 20),
                const SizedBox(width: 12),
                Expanded(child: Text(s.id == app.settings.hubId ? '${s.name} (общая папка)' : s.name)),
              ]),
            ),
        ],
      ),
    );
  }
  if (target == null) return;
  await lib.uploadFiles(audio, target);
}

/// Полоска загрузки в боковой панели
class UploadLine extends StatelessWidget {
  final bool compact;
  const UploadLine({super.key, required this.compact});

  @override
  Widget build(BuildContext context) {
    final lib = Services.of(context).lib;
    final u = lib.upload;
    if (!u.running) return const SizedBox.shrink();
    final overall = u.total == 0 ? null : (u.done + u.failed + u.fileProgress) / u.total;
    if (compact) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Center(
          child: Tooltip(
            message: 'Загружаю ${u.done + u.failed + 1} из ${u.total}',
            child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, value: overall)),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 10, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Загружаю ${u.done + u.failed + 1} из ${u.total}', style: const TextStyle(fontSize: 12, color: C.muted)),
        Text(u.current, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: C.faint)),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: overall),
      ]),
    );
  }
}

// Album artwork lookup is optional, non-destructive until Save is pressed.
class _DeezerCoverLookup extends StatefulWidget {
  final Track track;
  final TextEditingController title;
  final TextEditingController artist;
  final TextEditingController album;
  final CoverChoice choice;

  /// Кнопка «Из Deezer» стоит рядом с обложкой, а поиск ведёт это окно
  final DeezerCoverHook hook;

  const _DeezerCoverLookup({
    required this.track,
    required this.title,
    required this.artist,
    required this.album,
    required this.choice,
    required this.hook,
  });

  @override
  State<_DeezerCoverLookup> createState() => _DeezerCoverLookupState();
}

class _DeezerCoverLookupState extends State<_DeezerCoverLookup> {
  bool coverSearching = false;
  bool metadataSearching = false;
  String coverStatus = '';
  String metadataStatus = '';

  @override
  void initState() {
    super.initState();
    widget.hook.run = _lookupCover;
  }

  @override
  void dispose() {
    if (widget.hook.run == _lookupCover) widget.hook.run = null;
    super.dispose();
  }

  (String, String, String) get _fields => (
    widget.artist.text.trim(),
    widget.title.text.trim(),
    widget.album.text.trim(),
  );

  // Search only after the user presses «Найти обложку в Deezer».
  Future<void> _lookupCover() async {
    if (coverSearching) return;
    final query = _fields;
    widget.hook.busy.value = true;
    setState(() {
      coverSearching = true;
      coverStatus = 'Ищу обложку в Deezer…';
    });
    try {
      final artwork = await DeezerArt.find(
        artist: query.$1,
        title: query.$2,
        album: query.$3,
      ).timeout(const Duration(seconds: 14));
      if (!mounted) return;
      if (query != _fields) {
        AppLog.info('Deezer cover: metadata changed during lookup; skipping stale cover');
        setState(() => coverStatus = '');
        return;
      }
      if (artwork == null) {
        setState(() => coverStatus = 'Обложка в Deezer не найдена.');
        return;
      }
      // Always use the found image even when its resolution is lower.
      widget.choice.pick(PickedCover(artwork.bytes, 'jpg'));
      setState(() => coverStatus = 'Обложка Deezer подставлена.');
    } on TimeoutException {
      AppLog.warn('Deezer cover: lookup exceeded 14 seconds');
      if (mounted) {
        setState(() => coverStatus = 'Deezer не ответил. Попробуйте ещё раз.');
      }
    } catch (e, stack) {
      AppLog.error('Deezer cover: lookup failed', e, stack);
      if (mounted) {
        setState(() => coverStatus = 'Не удалось загрузить обложку.');
      }
    } finally {
      widget.hook.busy.value = false;
      if (mounted) setState(() => coverSearching = false);
    }
  }

  Future<void> _fillMetadata() async {
    if (metadataSearching) return;
    final query = _fields;
    setState(() {
      metadataSearching = true;
      metadataStatus = 'Ищу данные трека…';
    });
    try {
      final metadata = await DeezerArt.findMetadata(
        artist: query.$1,
        title: query.$2,
        album: query.$3,
      ).timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (query != _fields) {
        setState(() => metadataStatus =
            'Поля изменились во время поиска. Повторите запрос.');
        return;
      }
      if (metadata == null) {
        setState(() => metadataStatus =
            'Трек с таким названием и исполнителем не найден в Deezer.');
        return;
      }
      widget.title.text = metadata.title;
      widget.artist.text = metadata.artist;
      if (metadata.album.isNotEmpty) widget.album.text = metadata.album;
      setState(() => metadataStatus = 'Название, исполнитель и альбом заполнены.');
    } on TimeoutException {
      AppLog.warn('Deezer metadata: lookup exceeded 8 seconds');
      if (mounted) {
        setState(() => metadataStatus = 'Deezer не ответил. Попробуйте ещё раз.');
      }
    } catch (e, stack) {
      AppLog.error('Deezer metadata: lookup failed', e, stack);
      if (mounted) {
        setState(() => metadataStatus = 'Не удалось получить данные трека.');
      }
    } finally {
      if (mounted) setState(() => metadataSearching = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      OutlinedButton.icon(
        onPressed: metadataSearching ? null : _fillMetadata,
        icon: metadataSearching
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.auto_fix_high_rounded, size: 18),
        label: const Text('Заполнить из Deezer'),
      ),
      if (coverStatus.isNotEmpty) ...[
        const SizedBox(height: 6),
        Text(coverStatus, style: const TextStyle(color: C.muted, fontSize: 12)),
      ],
      if (metadataStatus.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(metadataStatus, style: const TextStyle(color: C.muted, fontSize: 12)),
      ],
    ]),
  );
}

// ---------- правка тегов ----------

Future<void> editTrackDialog(BuildContext context, Track t) async {
  final lib = Services.of(context).lib;
  final title = TextEditingController(text: t.title);
  final artist = TextEditingController(text: t.artist);
  Album? pickedAlbum;
  final album = TextEditingController(text: t.album);
  final choice = CoverChoice();
  final hook = DeezerCoverHook();
  final albumHasOwn = lib.albumCover(t.albumKey) != null;
  final ok = await showGlassDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Изменить трек', style: display(18)),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CoverEditorView(
              choice: choice,
              current: CoverImage(track: t, size: 120, radius: 0),
              canReset: t.customCover != null,
              note: albumHasOwn ? 'У альбома есть общая обложка. Отдельная обложка трека имеет приоритет.' : null,
              deezer: hook,
            ),
            const SizedBox(height: 18),
            const Text('Название', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            TextField(controller: title, autofocus: true),
            const SizedBox(height: 14),
            const Text('Исполнитель', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SuggestField(controller: artist, multi: true, source: () => libraryArtistSuggestions(lib)),
            const SizedBox(height: 14),
            const Text('Альбом', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SuggestField(controller: album,onChanged:(_)=>pickedAlbum=null,onPick:(ref){if(ref is Track)pickedAlbum=lib.albumOf(ref);}, source: () => libraryAlbumSuggestions(lib)),
            _DeezerCoverLookup(track: t, title: title, artist: artist, album: album, choice: choice, hook: hook),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена', style: TextStyle(color: C.muted))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
      ],
    ),
  );
  if (ok != true) return;
  if (title.text.trim().isEmpty) {
    lib.messages.add('Название не может быть пустым');
    return;
  }
  if(pickedAlbum!=null && pickedAlbum!.title==album.text.trim()){
    lib.assignRelease(pickedAlbum!.key,[t.id],extra:{'t':title.text.trim(),'a':artist.text.trim()});
  }else lib.editTrack(t.id, title: title.text.trim(), artist: artist.text.trim(), album: album.text.trim());
  if (!context.mounted || !choice.changed) return;
  final name = title.text.trim();
  choice.save(
    context,
    label: 'Обложка «$name»',
    shown: [(t.id, 'cv')],
    apply: (id, token) => lib.editTracks([t.id], {'cv': id}, token: token),
  );
}

/// Правка сразу нескольких треков: исполнитель, альбом и обложка. Меняется только то, что тронули.
/// Возвращает true, если правки сохранены.
Future<bool> editTracksDialog(BuildContext context, List<Track> tracks) async {
  if (tracks.isEmpty) return false;
  final app = Services.of(context);
  final lib = app.lib;
  String common(String Function(Track) f) {
    final first = f(tracks.first);
    return tracks.every((t) => f(t) == first) ? first : '';
  }

  final artist = TextEditingController(text: common((t) => t.artist));
  Album? pickedAlbum;
  final album = TextEditingController(text: common((t) => t.album));
  final artistMixed = artist.text.isEmpty && tracks.any((t) => t.artist.isNotEmpty);
  final albumMixed = album.text.isEmpty && tracks.any((t) => t.album.isNotEmpty);
  var artistDirty = false;
  var albumDirty = false;
  final choice = CoverChoice();
  final deezer = BatchDeezerDraft();
  final sameCover = tracks.map(app.covers.keyOf).toSet().length == 1;
  final anyAlbumOwn = tracks.any((t) => lib.albumCover(t.albumKey) != null);
  final ok = await showGlassDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Изменить ${countTracks(tracks.length)}', style: display(18)),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CoverEditorView(
              choice: choice,
              current: sameCover
                  ? CoverImage(track: tracks.first, size: 120, radius: 0)
                  : Container(
                      color: C.raised,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(10),
                      child: const Text('У треков разные обложки',
                          textAlign: TextAlign.center, style: TextStyle(color: C.muted, fontSize: 12)),
                    ),
              canReset: tracks.any((t) => t.customCover != null),
              note: anyAlbumOwn ? 'У части альбомов есть общие обложки. Отдельно найденная обложка трека будет иметь приоритет.' : null,
            ),
            BatchDeezerActions(tracks: tracks, draft: deezer),
            const SizedBox(height: 18),
            const Text('Исполнитель', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SuggestField(
              controller: artist,
              multi: true,
              source: () => libraryArtistSuggestions(lib),
              onChanged: (_) => artistDirty = true,
              decoration: InputDecoration(hintText: artistMixed ? 'Разные: оставить как есть' : null),
            ),
            const SizedBox(height: 14),
            const Text('Альбом', style: TextStyle(color: C.muted, fontSize: 13)),
            const SizedBox(height: 6),
            SuggestField(
              controller: album,
              source: () => libraryAlbumSuggestions(lib),
              onChanged: (_) {albumDirty=true;pickedAlbum=null;},
              onPick:(ref){if(ref is Track)pickedAlbum=lib.albumOf(ref);},
              decoration: InputDecoration(hintText: albumMixed ? 'Разные: оставить как есть' : null),
            ),
            const SizedBox(height: 14),
            const Text('Меняются только те поля, которые вы тронули. Изменения увидят все друзья, файлы на Диске не меняются.',
                style: TextStyle(color: C.faint, fontSize: 12, height: 1.4)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена', style: TextStyle(color: C.muted))),
        ValueListenableBuilder<bool>(
          valueListenable: deezer.busy,
          builder: (_, busy, __) => FilledButton(
            onPressed: busy ? null : () => Navigator.pop(ctx, true),
            child: const Text('Сохранить'),
          ),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  final commonFields = <String, String>{
    if (artistDirty) 'a': artist.text.trim(),
    if (albumDirty) 'al': album.text.trim(),
    if(albumDirty) 'release':pickedAlbum?.key??'',
    if(albumDirty) 'aa':pickedAlbum?.artist??'',
  };
  // Each found result belongs to its own track, not to all selected tracks.
  final perTrack = <String, Map<String, String>>{
    for (final entry in deezer.metadata.entries) entry.key: {...entry.value},
  };
  // Looked-up covers are staged until Save. Upload each distinct image to the
  // shared Cavey covers folder; uploadCover deduplicates matching image hashes.
  // Never lose the metadata results if an individual cover upload fails.
  if (!choice.changed && deezer.covers.isNotEmpty) {
    final ids = deezer.covers.keys.toList();
    var cursor = 0;
    var uploaded = 0;
    Future<void> worker() async {
      while (cursor < ids.length) {
        final id = ids[cursor++];
        final picked = deezer.covers[id]!;
        try {
          final coverId = await lib.uploadCover(picked.bytes, picked.ext);
          await app.covers.seed(coverId, picked.bytes);
          perTrack.putIfAbsent(id, () => <String, String>{})['cv'] = coverId;
          uploaded++;
        } catch (e) {
          AppLog.warn('Deezer: не удалось сохранить обложку трека $id', e);
        }
      }
    }
    await Future.wait([for (var i = 0; i < 3 && i < ids.length; i++) worker()]);
    if (uploaded != ids.length) {
      lib.messages.add('Обложки Deezer: сохранено $uploaded из ${ids.length}. '
          'Недоступные изображения пропущены.');
    }
  }
  if (commonFields.isNotEmpty) {
    for (final t in tracks) {
      perTrack.putIfAbsent(t.id, () => <String, String>{}).addAll(commonFields);
    }
  }
  perTrack.removeWhere((_, fields) => fields.isEmpty);
  final coverChanged = choice.changed && context.mounted;
  if (perTrack.isEmpty && !coverChanged) return false;
  if(albumDirty){
    final moved=tracks.map((t)=>t.id).toSet();
    final sources=tracks.map(lib.albumOf).whereType<Album>().toSet();
    for(final a in sources){
      if(a.key==pickedAlbum?.key)continue;
      perTrack['release:${a.key}']={'title':a.title,'artist':a.artist,'artTrack':a.coverTrack.id};
      for(final t in a.tracks.where((t)=>!moved.contains(t.id))){
        perTrack.putIfAbsent(t.id,()=>{})['release']=a.key;
      }
    }
    for(final t in pickedAlbum?.tracks??const <Track>[]){
      perTrack.putIfAbsent(t.id,()=>{})['release']=pickedAlbum!.key;
    }
  }
  if (perTrack.isNotEmpty) lib.setMeta(perTrack, label: 'Метаданные: ${countTracks(tracks.length)}');
  if (coverChanged) {
    // Общая обложка видна сразу, на Диск грузится в фоне
    choice.save(
      context,
      label: 'Обложка: ${countTracks(tracks.length)}',
      shown: [for (final t in tracks) (t.id, 'cv')],
      apply: (id, token) => lib.editTracks([for (final t in tracks) t.id], {'cv': id}, token: token),
    );
  }
  lib.messages.add('Изменено: ${countTracks(tracks.length)}');
  return true;
}
