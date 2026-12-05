import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/deezer_catalog_link.dart';
import '../core/deezer_mobile_download.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/web_info.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_home.dart';
import 'mobile_kit.dart';
import 'mobile_pages.dart';
import 'mobile_youtube_page.dart';
import 'mobile_hub.dart' show showAddMusic;

typedef _Catalog = ({String title, List<WebTrack> tracks, bool truncated});

class MobileDeezerPage extends StatefulWidget {
  const MobileDeezerPage({super.key, required this.services, required this.link});
  final MobileServices services;
  final DeezerCatalogLink link;

  @override
  State<MobileDeezerPage> createState() => _MobileDeezerPageState();
}

class _MobileDeezerPageState extends State<MobileDeezerPage> {
  late Future<_Catalog> _future = _load();
  bool _busy = false;
  MobileServices get s => widget.services;

  Future<_Catalog> _load() async {
    switch (widget.link.kind) {
      case DeezerCatalogKind.track:
        final t = await s.web.catalogTrackById(widget.link.id);
        return (title: t.title, tracks: [t], truncated: false);
      case DeezerCatalogKind.album:
        final (a, tracks) = await s.web.albumById(widget.link.id);
        return (title: a.title, tracks: tracks, truncated: false);
      case DeezerCatalogKind.playlist:
        return s.web.catalogPlaylistById(widget.link.id);
    }
  }

  List<Track> _matches(List<WebTrack> tracks) {
    final byKey = <String, List<Track>>{};
    for (final t in s.library.allTracks) {
      byKey.putIfAbsent(LibraryController.dupKey(t.artist, t.title), () => []).add(t);
      final canonical = LibraryController.dupKey(t.displayArtist, t.title);
      final raw = LibraryController.dupKey(t.artist, t.title);
      if (canonical != raw) byKey.putIfAbsent(canonical, () => []).add(t);
    }
    final ids = <String>{};
    final result = <Track>[];
    for (final remote in tracks) {
      final candidates = byKey[LibraryController.dupKey(remote.artist, remote.title)] ?? const <Track>[];
      final same = remote.album.isEmpty ? candidates : candidates.where((t) =>
          t.album.trim().toLowerCase() == remote.album.trim().toLowerCase()).toList();
      if (same.length == 1 && ids.add(same.first.id)) result.add(same.first);
    }
    return result;
  }

  Future<void> _download(List<Track> tracks) async {
    if (_busy || tracks.isEmpty) return;
    setState(() => _busy = true);
    try {
      await s.cache.setTracksOffline(tracks.map((t) => t.id), true);
      if (mounted) toast(context, 'Добавлено в очередь Cavey: ${tracks.length}');
    } catch (e) {
      if (mounted) toast(context, 'Ошибка загрузки: $e');
    } finally { if (mounted) setState(() => _busy = false); }
  }

  /// Скачивает полный аудио из Deezer по ARL в общую библиотеку
  Future<void> _downloadFromDeezer(List<WebTrack> tracks) async {
    if (_busy || tracks.isEmpty) return;
    final dz = s.deezerDownload;
    if (!dz.hasArl) {
      // Показываем поле для ARL
      final ctl = TextEditingController();
      final arl = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: C.panel,
          title: const Text('Deezer ARL'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Вставьте ARL-куку из вашего Deezer-аккаунта.', style: TextStyle(height: 1.4)),
            const SizedBox(height: 12),
            TextField(controller: ctl, decoration: const InputDecoration(hintText: 'arl=…'), autofocus: true),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
            TextButton(
              onPressed: () => Navigator.pop(d, ctl.text.trim()),
              child: const Text('Сохранить и скачать'),
            ),
          ],
        ),
      );
      if (arl == null || arl.isEmpty) return;
      dz.setArl(arl);
    }
    final added = dz.enqueueMany(tracks);
    if (mounted) {
      toast(context, added == 0 ? 'Все треки уже в очереди' : 'Добавлено в очередь Deezer: $added');
    }
  }

  Future<void> _openOfficial() async {
    try {
      if (!await launchUrl(widget.link.uri, mode: LaunchMode.externalApplication) && mounted) {
        toast(context, 'Не удалось открыть Deezer');
      }
    } catch (_) { if (mounted) toast(context, 'Не удалось открыть Deezer'); }
  }

  @override
  void dispose() {
    s.preview.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Catalog>(
    future: _future,
    builder: (_, snap) {
      if (!snap.hasData) {
        return SubPage(services: s, title: 'Deezer',
        child: Center(child: snap.hasError
          ? Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Каталог недоступен', style: TextStyle(color: C.muted)),
              TextButton(onPressed: () => setState(() => _future = _load()), child: const Text('Повторить')),
              TextButton(onPressed: _openOfficial, child: const Text('Открыть в Deezer')),
            ])
          : const CircularProgressIndicator()));
      }
      final catalog = snap.data!;
      return AnimatedBuilder(animation: s.library, builder: (_, __) {
        final found = _matches(catalog.tracks);
        final dz = s.deezerDownload;
        final downloading = dz.busy;
        return KitPage(services: s, title: catalog.title, subtitle: 'Deezer · ${catalog.tracks.length} треков',
          actions: [IconButton(tooltip: 'Открыть в Deezer', icon: const Icon(Icons.open_in_new_rounded), onPressed: _openOfficial)],
          slivers: [
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('В медиатеке Cavey найдено: ${found.length} из ${catalog.tracks.length}',
                  style: const TextStyle(color: C.muted)),
                const SizedBox(height: 8),
                if (found.isNotEmpty) ...[
                  FilledButton.icon(onPressed: _busy ? null : () => _download(found),
                    icon: const Icon(Icons.download_rounded), label: const Text('Скачать найденное из Cavey')),
                  if (s.library.me != null && widget.link.kind != DeezerCatalogKind.track)
                    OutlinedButton.icon(icon: const Icon(Icons.playlist_add_rounded), label: const Text('Создать плейлист из найденного'),
                      onPressed: () async {
                        final ok = await confirm(context, 'Создать плейлист?', 'Будет добавлено ${found.length} уже доступных треков. Остальные не скачиваются.');
                        if (ok && mounted && s.library.me != null) {
                          final ids = found.map((t) => t.id).where((id) => s.library.data.tracks[id] != null && !s.library.data.hidden.contains(id)).toList();
                          if (ids.isNotEmpty && mounted) {
                            s.library.createPlaylist(catalog.title, ids);
                            toast(context, 'Плейлист создан');
                          }
                        }
                      }),
                ],
                // Новый: скачивание полного аудио из Deezer по ARL
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFA23DFF),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _busy || downloading ? null : () => _downloadFromDeezer(catalog.tracks),
                  icon: const Icon(Icons.file_download_rounded),
                  label: Text(
                    dz.hasArl
                        ? (downloading ? 'Скачивание из Deezer…' : 'Скачать полный аудио из Deezer')
                        : 'Скачать из Deezer (нужен ARL)',
                  ),
                ),
                if (dz.error != null)
                  Padding(padding: const EdgeInsets.only(top: 6), child: Text(
                    dz.error!, style: const TextStyle(color: C.danger, fontSize: 12))),
                const SizedBox(height: 8),
                OutlinedButton.icon(onPressed: () => showAddMusic(context, s), icon: const Icon(Icons.upload_file_rounded), label: const Text('Импортировать свой аудиофайл')),
                if (catalog.tracks.length == 1)
                  OutlinedButton.icon(onPressed: _busy ? null : () => showAddMusic(context, s, catalogTrack: catalog.tracks.single),
                    icon: const Icon(Icons.audio_file_rounded), label: const Text('Импортировать с тегами Deezer')),
                if (catalog.tracks.length == 1) TextButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MobileYoutubePage(
                    services: s, initialInput: '${catalog.tracks.first.artist} ${catalog.tracks.first.title}',
                  ))),
                  icon: const Icon(Icons.search_rounded), label: const Text('Отдельно поискать на YouTube')),
                const SizedBox(height: 8),
                const Text('Каталог предоставляет метаданные и доступные отрывки. Полное аудио из Deezer скачивается по ARL-куке (см. настройки Deezer в загрузках).',
                  style: TextStyle(color: C.muted, fontSize: 13, height: 1.4)),
                if (catalog.truncated) const Text('Показаны первые 2000 записей.', style: TextStyle(color: C.muted)),
                const SizedBox(height: 14),
              ],
            ))),
            // Очередь Deezer-загрузок
            if (dz.jobs.isNotEmpty) ...[
              const SliverToBoxAdapter(child: KitSection('Очередь Deezer')),
              SliverList.builder(itemCount: dz.jobs.length,
                itemBuilder: (_, i) {
                  final j = dz.jobs[dz.jobs.length - 1 - i];
                  final active = identical(j, dz.active);
                  return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Glass(
                    radius: 16, color: C.surface, child: Padding(padding: const EdgeInsets.all(12), child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Text('${j.artist} — ${j.title}', maxLines: 2, overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 4),
                        Text(j.status, style: TextStyle(color: j.state == MobileDeezerState.failed ? C.danger : C.muted, fontSize: 13)),
                        if (active) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                          child: LinearProgressIndicator(value: j.progress > 0 ? j.progress : null)),
                        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                          if (j.retryable) TextButton(onPressed: () => dz.retry(j), child: const Text('Повторить')),
                          if ((active && j.state == MobileDeezerState.running) || j.state == MobileDeezerState.queued)
                            TextButton(onPressed: () => dz.cancel(j), child: const Text('Отмена')),
                          if (!active && j.state != MobileDeezerState.queued)
                            IconButton(tooltip: 'Убрать из истории', icon: const Icon(Icons.close_rounded),
                              onPressed: () => dz.remove(j)),
                        ]),
                      ],
                    )),
                  ));
                }),
            ],
            SliverList.builder(itemCount: catalog.tracks.length,
              itemBuilder: (_, i) => Row(children: [
                Expanded(child: WebTrackTile(services: s, track: catalog.tracks[i])),
                IconButton(tooltip: 'Импортировать свой файл с тегами',
                  icon: const Icon(Icons.audio_file_rounded),
                  onPressed: () => showAddMusic(context, s, catalogTrack: catalog.tracks[i])),
                const SizedBox(width: 8),
              ])),
          ],
        );
      });
    },
  );
}
