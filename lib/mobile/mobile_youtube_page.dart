import 'package:flutter/material.dart';

import '../core/deezer_catalog_link.dart';
import '../core/web_info.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_deezer.dart';
import 'mobile_download_job.dart';
import 'mobile_home.dart' show Glass;
import 'mobile_kit.dart';
import 'mobile_pages.dart';
import 'mobile_youtube_service.dart';
import '../core/deezer_mobile_download.dart';

/// Both providers use the same entry point, but catalog-only Deezer results
/// must never be treated as downloadable audio.
class MobileYoutubePage extends StatefulWidget {
  const MobileYoutubePage({super.key, required this.services, this.initialInput = '',
    this.initialFolder, this.initialDeezer = false});
  final MobileServices services;
  final String initialInput;
  final String? initialFolder;
  final bool initialDeezer;

  @override
  State<MobileYoutubePage> createState() => _MobileYoutubePageState();
}

class _MobileYoutubePageState extends State<MobileYoutubePage> {
  late final TextEditingController input = TextEditingController(text: widget.initialInput);
  late bool deezer = widget.initialDeezer;
  bool addToLibrary = true;
  String? folder;
  bool searching = false;
  String? message;
  List<MobileYoutubeEntry> videos = [];
  List<WebTrack> tracks = [];
  List<WebAlbum> albums = [];
  final selected = <String>{};
  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final folders = s.library.data.sources;
    final preferred = widget.initialFolder ?? s.settings.viewOf('mobile.uploadFolder', '');
    folder = folders.any((f) => f.id == preferred) ? preferred : (folders.isEmpty ? null : folders.first.id);
    addToLibrary = folder != null;
  }

  @override
  void dispose() { input.dispose(); super.dispose(); }

  Future<void> _open(DeezerCatalogLink link) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MobileDeezerPage(services: s, link: link)));

  Future<void> _guard(Future<void> Function() task) async {
    if (searching) return;
    setState(() { searching = true; message = null; });
    try { await task(); }
    catch (e) { if (mounted) setState(() => message = e.toString()); }
    finally { if (mounted) setState(() => searching = false); }
  }

  Future<void> _submit() => _guard(() async {
    final raw = input.text.trim();
    if (raw.isEmpty) return;
    final link = DeezerCatalogLink.parse(raw);
    if (link != null) { await _open(link); return; }
    if (deezer) {
      if (raw.contains('://')) throw const FormatException('Введите название или полную ссылку Deezer');
      final results = await s.web.search(raw);
      if (mounted) setState(() { tracks = results.tracks; albums = results.albums; });
      return;
    }
    if (MobileYoutubeService.isYoutubeUrl(raw)) {
      final count = await s.youtube.enqueue([(url: raw, title: '')],
        uploadFolderId: addToLibrary ? folder : null);
      if (mounted) setState(() => message = count == 0 ? 'Уже есть в очереди или истории' : 'Добавлено в очередь');
      return;
    }
    final result = await s.youtube.resolve(raw);
    if (mounted) setState(() { videos = result; selected.clear(); });
  });

  Future<void> _enqueueSelection() => _guard(() async {
    final chosen = videos.where((v) => selected.contains(v.id));
    if (chosen.isEmpty) return;
    final n = await s.youtube.enqueue(chosen.map((v) => (url: v.url, title: v.title)),
      uploadFolderId: addToLibrary ? folder : null);
    if (mounted) setState(() { selected.clear(); message = 'Добавлено в очередь: $n'; });
  });

  Future<void> _jobAction(Future<void> Function() task) async {
    try { await task(); }
    catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _deezerArlSet() async {
    final ctl = TextEditingController(text: s.library.settings.viewOf('deezer.arl', ''));
    final arl = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.panel,
        title: const Text('Deezer ARL'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Вставьте ARL-куку из вашего Deezer-аккаунта.\n'
              'Получить: https://www.deezer.com → Settings → Advanced → ARL',
              style: TextStyle(height: 1.4, fontSize: 13)),
          const SizedBox(height: 12),
          TextField(controller: ctl, decoration: const InputDecoration(hintText: 'arl=…'), autofocus: true),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
          TextButton(
            onPressed: () => Navigator.pop(d, ctl.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (arl != null && arl.isNotEmpty) {
      s.deezerDownload.setArl(arl);
      if (mounted) toast(context, 'ARL сохранён');
    }
  }

  List<Widget> _deezerJobSlivers(MobileServices s) {
    final dz = s.deezerDownload;
    if (dz.jobs.isEmpty) return const [];
    final jobs = dz.jobs;
    final reversed = jobs.reversed.toList();
    return [
      SliverToBoxAdapter(child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(children: [
          Expanded(child: Text('Очередь Deezer: ${jobs.length}',
              style: const TextStyle(color: C.muted, fontSize: 13))),
          TextButton(onPressed: dz.busy ? null : () => dz.clearFinished(),
              child: const Text('Очистить завершённые')),
        ]))),
      SliverList.builder(itemCount: jobs.length,
        itemBuilder: (_, i) {
          final j = reversed[i];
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
                  if (active || j.state == MobileDeezerState.queued)
                    TextButton(onPressed: () => dz.cancel(j), child: const Text('Отмена')),
                  if (!active && j.state != MobileDeezerState.queued)
                    IconButton(tooltip: 'Убрать', icon: const Icon(Icons.close_rounded),
                      onPressed: () => dz.remove(j)),
                ]),
              ],
            )),
          ));
        }),
    ];
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([s.youtube, s.library, s.library.uploadQueue, s.deezerDownload]),
    builder: (_, __) {
      final yt = s.youtube;
      final folders = s.library.data.sources;
      final validFolder = folders.any((f) => f.id == folder) ? folder : null;
      final jobs = yt.jobs.where((j) => j.owner == (s.library.me ?? '') &&
        j.hub == (s.settings.hubId ?? '')).toList().reversed.toList();
      final locked = searching || (addToLibrary && validFolder == null && !deezer);
      return KitPage(services: s, title: 'Загрузки музыки',
        subtitle: 'YouTube / YouTube Music и Deezer', slivers: [
          SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SegmentedButton<bool>(
                segments: const [ButtonSegment(value: false, label: Text('YouTube')), ButtonSegment(value: true, label: Text('Deezer'))],
                selected: {deezer},
                onSelectionChanged: searching ? null : (v) => setState(() {
                  deezer = v.first; message = null; tracks = []; albums = []; videos = []; selected.clear();
                }),
              ),
              const SizedBox(height: 12),
              TextField(controller: input, enabled: !searching, textInputAction: TextInputAction.search,
                onSubmitted: (_) { if (!locked) _submit(); },
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: 'Ссылка или исполнитель и название', prefixIcon: Icon(Icons.search_rounded))),
              const SizedBox(height: 8),
              if (!deezer) ...[
                SwitchListTile(contentPadding: EdgeInsets.zero,
                  title: const Text('Добавить в Google Drive'), value: addToLibrary,
                  onChanged: folders.isEmpty || searching ? null : (v) => setState(() => addToLibrary = v)),
                if (addToLibrary) DropdownButtonFormField<String>(
                  value: validFolder, isExpanded: true, decoration: const InputDecoration(labelText: 'Папка библиотеки'),
                  items: [for (final f in folders) DropdownMenuItem(value: f.id, child: Text(f.name, overflow: TextOverflow.ellipsis))],
                  onChanged: searching ? null : (v) => setState(() => folder = v),
                ),
              ],
              const SizedBox(height: 8),
              FilledButton.icon(onPressed: locked || input.text.trim().isEmpty ? null : _submit,
                icon: Icon(!deezer && MobileYoutubeService.isYoutubeUrl(input.text) ? Icons.download_rounded : Icons.search_rounded),
                label: Text(searching ? 'Получаю данные…' : !deezer && MobileYoutubeService.isYoutubeUrl(input.text) ? 'В очередь' : 'Найти / открыть')),
              if (searching) const LinearProgressIndicator(),
              if (message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(message!, style: const TextStyle(color: C.muted))),
              if (deezer) const Padding(padding: EdgeInsets.only(top: 8), child: Text(
                'Deezer: поиск и отрывки, импорт доступных записей из медиатеки. Полный каталог не экспортируется через публичный API.',
                style: TextStyle(color: C.muted, fontSize: 13))),
              if (!deezer && videos.isNotEmpty) Row(children: [
                Expanded(child: Text('Найдено: ${videos.length} · до 100 треков', style: const TextStyle(color: C.muted))),
                TextButton(onPressed: () => setState(() {
                  if (selected.length == videos.length) { selected.clear(); }
                  else { selected.addAll(videos.map((v) => v.id)); }
                }), child: const Text('Выбрать все')),
              ]),
              if (!deezer && selected.isNotEmpty) OutlinedButton.icon(
                onPressed: locked ? null : _enqueueSelection, icon: const Icon(Icons.download_rounded),
                label: Text('В очередь: ${selected.length}')),
            ],
          ))),
          if (!deezer && videos.isNotEmpty)
            SliverList.builder(itemCount: videos.length, itemBuilder: (_, i) {
              final v = videos[i];
              return CheckboxListTile(
                value: selected.contains(v.id), onChanged: (on) => setState(() {
                  if (on == true) { selected.add(v.id); } else { selected.remove(v.id); }
                }), title: Text(v.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(v.channel, maxLines: 1, overflow: TextOverflow.ellipsis),
              );
            }),
          if (deezer && tracks.isNotEmpty) ...[
            const SliverToBoxAdapter(child: KitSection('Треки')),
            SliverList.builder(itemCount: tracks.length, itemBuilder: (_, i) {
              final t = tracks[i];
              return ListTile(leading: const Icon(Icons.music_note_rounded),
                title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _open(DeezerCatalogLink(DeezerCatalogKind.track, t.id)));
            }),
          ],
          if (deezer && albums.isNotEmpty) ...[
            const SliverToBoxAdapter(child: KitSection('Альбомы')),
            SliverList.builder(itemCount: albums.length, itemBuilder: (_, i) {
              final a = albums[i];
              return ListTile(leading: const Icon(Icons.album_rounded),
                title: Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(a.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => _open(DeezerCatalogLink(DeezerCatalogKind.album, a.id)));
            }),
          ],
          // ── Deezer: ARL-настройки и очередь ──
          const SliverToBoxAdapter(child: KitSection('Deezer (полное аудио)')),
          SliverToBoxAdapter(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Glass(radius: 16, color: C.surface, child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.key_rounded, size: 20, color: Color(0xFFA23DFF)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(
                    s.deezerDownload.hasArl ? 'ARL сохранён' : 'ARL не задан',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
                  TextButton(
                    onPressed: _deezerArlSet,
                    child: Text(s.deezerDownload.hasArl ? 'Изменить' : 'Указать'),
                  ),
                ]),
                const SizedBox(height: 4),
                const Text(
                  'Полное аудио из Deezer скачивается по ARL-куке. '
                  'Без ARL доступны только 30-секундные отрывки.',
                  style: TextStyle(color: C.muted, fontSize: 12, height: 1.4)),
              ],
            )),
          ))),
          ..._deezerJobSlivers(s),
          // ── YouTube: очередь и история ──
          const SliverToBoxAdapter(child: KitSection('Очередь и история')),
          if (s.library.uploadQueue.count > 0) SliverToBoxAdapter(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(children: [
              Expanded(child: Text('Ожидают Google Drive: ${s.library.uploadQueue.count}', style: const TextStyle(color: C.muted))),
              TextButton(onPressed: s.library.uploadQueue.retrying ? null : () => _jobAction(() => s.library.retryPendingUploads(manual: true)), child: const Text('Повторить')),
            ]))),
          if (jobs.isEmpty) const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(20),
            child: Text('Пока нет заданий', style: TextStyle(color: C.muted))))
          else SliverList.builder(itemCount: jobs.length, itemBuilder: (_, i) {
            final j = jobs[i];
            final active = identical(j, yt.active);
            return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Glass(
              radius: 16, color: C.surface, child: Padding(padding: const EdgeInsets.all(12), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(j.title.isEmpty ? j.url : j.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text(j.status, style: TextStyle(color: j.state == MobileDownloadState.failed ? C.danger : C.muted, fontSize: 13)),
                  if (active) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(value: j.progress > 0 ? j.progress : null)),
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    if (j.retryable) TextButton(onPressed: () => _jobAction(() => yt.retry(j)), child: const Text('Повторить')),
                    if ((active && !yt.uploading) || j.state == MobileDownloadState.queued)
                      TextButton(onPressed: () => _jobAction(() => yt.cancel(j)), child: const Text('Отмена')),
                    if (!active && j.state != MobileDownloadState.queued)
                      IconButton(tooltip: 'Убрать из истории', icon: const Icon(Icons.close_rounded),
                        onPressed: () => _jobAction(() => yt.remove(j))),
                  ]),
                ],
              )),
            ));
          }),
          const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(20), child: Text(
            'Загрузка продолжается после закрытия экрана, пока работает процесс Cavey. После остановки процесса используйте «Повторить». '
            'Отмена активной загрузки срабатывает на контрольной точке; отправка на Drive не прерывается. '
            'Скачивайте только аудио, на которое у вас есть разрешение.',
            style: TextStyle(color: C.muted, fontSize: 12, height: 1.4)))),
        ]);
    },
  );
}
