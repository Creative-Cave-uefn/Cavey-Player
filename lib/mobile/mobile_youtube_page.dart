import 'package:flutter/material.dart';

import '../core/deezer_catalog_link.dart';
import '../core/deezer_mobile_download.dart';
import '../core/web_info.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_download_job.dart';
import 'mobile_kit.dart';
import 'mobile_pages.dart';
import 'mobile_youtube_service.dart';

/// Compatibility route for older entry points; the same panel lives in AddMusicSheet.
class MobileYoutubePage extends StatelessWidget {
  const MobileYoutubePage({super.key, required this.services, this.initialInput = '',
    this.initialFolder, this.initialDeezer = false});
  final MobileServices services;
  final String initialInput;
  final String? initialFolder;
  final bool initialDeezer;

  @override
  Widget build(BuildContext context) => KitPage(services: services, title: 'Добавить музыку',
    slivers: [SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20),
      child: MobileDownloadPanel(services: services, initialInput: initialInput,
        initialFolder: initialFolder, initialDeezer: initialDeezer)))]);
}

/// Search, explicit selection and both provider queues without leaving the sheet.
class MobileDownloadPanel extends StatefulWidget {
  const MobileDownloadPanel({super.key, required this.services, this.initialInput = '',
    this.initialFolder, this.initialDeezer = false, this.externalFolder = false,
    this.initialQueue = false});
  final MobileServices services;
  final String initialInput;
  final String? initialFolder;
  final bool initialDeezer, externalFolder, initialQueue;

  @override
  State<MobileDownloadPanel> createState() => _MobileDownloadPanelState();
}

class _MobileDownloadPanelState extends State<MobileDownloadPanel> {
  late final TextEditingController input = TextEditingController(text: widget.initialInput);
  late bool deezer = widget.initialDeezer;
  late bool queue = widget.initialQueue;
  bool searching = false, addToLibrary = true;
  String? folder, message;
  List<MobileYoutubeEntry> videos = [];
  List<WebTrack> tracks = [];
  List<WebAlbum> albums = [];
  final selectedVideos = <String>{};
  final selectedTracks = <int>{};
  int resultLimit = 40, queueLimit = 30;
  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final sources = s.library.data.sources;
    final preferred = widget.initialFolder ?? s.settings.viewOf('mobile.uploadFolder', '');
    folder = sources.any((f) => f.id == preferred) ? preferred : sources.firstOrNull?.id;
    addToLibrary = folder != null;
    if (widget.initialInput.trim().isNotEmpty && !queue) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _search(); });
    }
  }

  @override
  void dispose() { input.dispose(); super.dispose(); }

  String? get destination => widget.externalFolder ? widget.initialFolder : folder;
  bool get validDestination => !addToLibrary ||
      (destination != null && s.library.data.sources.any((f) => f.id == destination) && s.library.me != null);

  void _reset() {
    videos = []; tracks = []; albums = [];
    selectedVideos.clear(); selectedTracks.clear(); resultLimit = 40; message = null;
  }

  Future<void> _guard(Future<void> Function() task) async {
    if (searching) return;
    setState(() { searching = true; message = null; });
    try { await task(); }
    catch (e) { if (mounted) setState(() => message = e.toString()); }
    finally { if (mounted) setState(() => searching = false); }
  }

  Future<void> _search() => _guard(() async {
    final raw = input.text.trim();
    if (raw.isEmpty) return;
    setState(_reset);
    if (deezer) {
      final link = DeezerCatalogLink.parse(raw);
      if (link != null) {
        List<WebTrack> found;
        String? info;
        switch (link.kind) {
          case DeezerCatalogKind.track:
            found = [await s.web.catalogTrackById(link.id)];
            break;
          case DeezerCatalogKind.album:
            final (_, items) = await s.web.albumById(link.id);
            found = items;
            break;
          case DeezerCatalogKind.playlist:
            final result = await s.web.catalogPlaylistById(link.id);
            found = result.tracks;
            if (result.truncated) info = 'Показана доступная часть плейлиста';
            break;
        }
        if (mounted) setState(() { tracks = found; message = info; });
      } else {
        if (raw.contains('://')) throw const FormatException('Введите ссылку Deezer или название');
        final result = await s.web.search(raw);
        if (mounted) setState(() { tracks = result.tracks; albums = result.albums; });
      }
    } else {
      final catalog = DeezerCatalogLink.parse(raw);
      var query = raw;
      if (catalog != null) {
        if (catalog.kind != DeezerCatalogKind.track) throw const FormatException('Для поиска YouTube введите название трека или ссылку YouTube');
        final track = await s.web.catalogTrackById(catalog.id);
        query = '${track.artist} ${track.title}';
      }
      final found = await s.youtube.resolve(query);
      if (mounted) setState(() => videos = found);
    }
    if (mounted && videos.isEmpty && tracks.isEmpty && albums.isEmpty) {
      setState(() => message = 'Ничего не найдено');
    }
  });

  Future<void> _album(WebAlbum album) => _guard(() async {
    final (_, found) = await s.web.albumById(album.id);
    if (mounted) setState(() {
      _reset(); tracks = found; message = album.title;
    });
  });

  Future<void> _setArl() async {
    final ctl = TextEditingController();
    try {
      final value = await showDialog<String>(context: context, builder: (d) => AlertDialog(
        backgroundColor: C.panel, title: const Text('Deezer ARL'),
        content: TextField(controller: ctl, obscureText: true, autocorrect: false,
          enableSuggestions: false, decoration: const InputDecoration(labelText: 'ARL аккаунта')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(d, ctl.text.trim()), child: const Text('Сохранить')),
        ]));
      if (value != null && value.isNotEmpty) s.deezerDownload.setArl(value);
    } finally { ctl.dispose(); }
  }

  Future<void> _enqueue() => _guard(() async {
    if (!validDestination) throw StateError('Выберите доступную папку или сохранение на телефон');
    final target = addToLibrary ? destination : null;
    int count;
    if (deezer) {
      if (!s.deezerDownload.hasArl) {
        await _setArl();
        if (!mounted || !s.deezerDownload.hasArl) return;
      }
      count = s.deezerDownload.enqueueMany(tracks.where((t) => selectedTracks.contains(t.id)),
        uploadFolderId: target, localOnly: !addToLibrary);
    } else {
      count = await s.youtube.enqueue(videos.where((v) => selectedVideos.contains(v.id))
        .map((v) => (url: v.url, title: v.title)), uploadFolderId: target);
    }
    if (mounted) setState(() {
      selectedTracks.clear(); selectedVideos.clear();
      message = count == 0 ? 'Уже в очереди или достигнут лимит' : 'Добавлено в очередь: $count';
      if (count > 0) queue = true;
    });
  });

  Future<void> _action(Future<void> Function() action) async {
    try { await action(); }
    catch (e) { if (mounted) setState(() => message = e.toString()); }
  }

  Widget _searchBody() {
    final count = deezer ? selectedTracks.length : selectedVideos.length;
    final total = deezer ? tracks.map((t) => t.id).toSet().length : videos.length;
    final sources = s.library.data.sources;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, label: Text('Deezer'), icon: Icon(Icons.music_note_rounded)),
          ButtonSegment(value: false, label: Text('YouTube'), icon: Icon(Icons.play_circle_outline_rounded)),
        ],
        selected: {deezer},
        onSelectionChanged: searching ? null : (v) => setState(() { deezer = v.first; _reset(); }),
      ),
      const SizedBox(height: 10),
      TextField(controller: input, enabled: !searching, textInputAction: TextInputAction.search,
        onChanged: (_) => setState(_reset), onSubmitted: (_) => _search(),
        decoration: InputDecoration(hintText: deezer ? 'Трек, альбом или ссылка Deezer' : 'Название или ссылка YouTube',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: IconButton(tooltip: 'Найти', onPressed: searching || input.text.trim().isEmpty ? null : _search,
            icon: const Icon(Icons.arrow_forward_rounded)))),
      if (searching) const LinearProgressIndicator(),
      if (deezer) Row(children: [
        Expanded(child: Text(s.deezerDownload.hasArl ? 'Deezer: аккаунт подключён' : 'Для полного аудио нужен ARL',
          style: const TextStyle(color: C.muted, fontSize: 12))),
        TextButton(onPressed: searching ? null : _setArl, child: const Text('ARL')),
      ]),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Добавить в Google Drive'),
        subtitle: Text(addToLibrary ? 'В выбранную папку библиотеки' : 'Сохранить на телефон'),
        value: addToLibrary, onChanged: searching || sources.isEmpty ? null : (v) => setState(() => addToLibrary = v)),
      if (addToLibrary && !widget.externalFolder) DropdownButtonFormField<String>(
        value: sources.any((f) => f.id == folder) ? folder : null, isExpanded: true,
        decoration: const InputDecoration(labelText: 'Папка библиотеки'),
        items: [for (final f in sources) DropdownMenuItem(value: f.id, child: Text(f.name, overflow: TextOverflow.ellipsis))],
        onChanged: searching ? null : (v) => setState(() => folder = v)),
      if (total > 0) ...[
        Row(children: [
          Expanded(child: Text('Выбрано $count из $total', style: const TextStyle(color: C.muted))),
          TextButton(onPressed: searching ? null : () => setState(() {
            if (deezer) {
              if (count == total) { selectedTracks.clear(); }
              else { selectedTracks.addAll(tracks.map((t) => t.id)); }
            } else {
              if (count == total) { selectedVideos.clear(); }
              else { selectedVideos.addAll(videos.map((v) => v.id)); }
            }
          }), child: Text(count == total ? 'Снять выбор' : 'Выбрать все')),
        ]),
        FilledButton.icon(onPressed: searching || count == 0 || !validDestination ? null : _enqueue,
          icon: const Icon(Icons.download_rounded), label: Text('В очередь · $count')),
        const SizedBox(height: 6),
      ],
      if (deezer) ...[
        for (final t in tracks.take(resultLimit)) CheckboxListTile(
          contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.trailing,
          secondary: NetImage(url: t.cover, size: 48), title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
          value: selectedTracks.contains(t.id), onChanged: searching ? null : (on) => setState(() {
            if (on == true) { selectedTracks.add(t.id); } else { selectedTracks.remove(t.id); }
          })),
        if (tracks.length > resultLimit) TextButton(onPressed: () => setState(() => resultLimit += 40), child: const Text('Показать ещё')),
        if (albums.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Альбомы')),
        for (final a in albums.take(20)) ListTile(contentPadding: EdgeInsets.zero,
          leading: NetImage(url: a.cover, size: 48), title: Text(a.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(a.artist), trailing: const Icon(Icons.chevron_right_rounded),
          onTap: searching ? null : () => _album(a)),
      ] else ...[
        for (final v in videos.take(resultLimit)) CheckboxListTile(contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.play_circle_outline_rounded), title: Text(v.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(v.channel, maxLines: 1, overflow: TextOverflow.ellipsis),
          value: selectedVideos.contains(v.id), onChanged: searching ? null : (on) => setState(() {
            if (on == true) { selectedVideos.add(v.id); } else { selectedVideos.remove(v.id); }
          })),
        if (videos.length > resultLimit) TextButton(onPressed: () => setState(() => resultLimit += 40), child: const Text('Показать ещё')),
      ],
    ]);
  }

  Widget _jobCard({required String title, required String artist, required String provider,
    required String status, required bool active, required bool failed, required double progress,
    String cover = '', VoidCallback? retry, VoidCallback? cancel, VoidCallback? remove}) => Card(
      margin: const EdgeInsets.symmetric(vertical: 4), child: Padding(padding: const EdgeInsets.all(10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          NetImage(url: cover, size: 46),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(artist.isEmpty ? provider : '$artist · $provider', maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: C.muted, fontSize: 12)),
          ])),
          if (remove != null) IconButton(tooltip: 'Убрать из истории', onPressed: remove, icon: const Icon(Icons.close_rounded)),
        ]),
        const SizedBox(height: 6),
        Text(status, style: TextStyle(color: failed ? C.danger : C.muted, fontSize: 13)),
        if (active) Padding(padding: const EdgeInsets.only(top: 8),
          child: LinearProgressIndicator(value: progress > 0 ? progress : null)),
        if (retry != null || cancel != null) Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          if (retry != null) TextButton(onPressed: retry, child: const Text('Повторить')),
          if (cancel != null) TextButton(onPressed: cancel, child: const Text('Отмена')),
        ]),
      ])));

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([s.youtube, s.deezerDownload, s.library, s.library.uploadQueue]),
    builder: (_, __) {
      final yt = s.youtube, dz = s.deezerDownload;
      final yJobs = yt.jobs.where((j) => j.owner == (s.library.me ?? '') && j.hub == (s.settings.hubId ?? '')).toList();
      final dJobs = dz.jobs.where(dz.visible).toList();
      final pending = yJobs.where((j) => j.state == MobileDownloadState.queued || identical(j, yt.active)).length +
        dJobs.where((j) => j.state == MobileDeezerState.queued || identical(j, dz.active)).length;
      final cards = <({int priority, Widget widget})>[
        for (final j in yJobs) (priority: identical(j, yt.active) ? 0 : j.state == MobileDownloadState.queued ? 1 : j.retryable ? 2 : 3,
          widget: _jobCard(title: j.title.isEmpty ? j.url : j.title, artist: '', provider: 'YouTube',
            status: j.status, active: identical(j, yt.active), failed: j.retryable, progress: j.progress,
            retry: j.retryable ? () => _action(() => yt.retry(j)) : null,
            cancel: (identical(j, yt.active) && !yt.uploading) || j.state == MobileDownloadState.queued ? () => _action(() => yt.cancel(j)) : null,
            remove: !identical(j, yt.active) && j.state != MobileDownloadState.queued ? () => _action(() => yt.remove(j)) : null)),
        for (final j in dJobs) (priority: identical(j, dz.active) ? 0 : j.state == MobileDeezerState.queued ? 1 : j.retryable ? 2 : 3,
          widget: _jobCard(title: j.title, artist: j.artist, cover: j.cover, provider: 'Deezer',
            status: j.status, active: identical(j, dz.active), failed: j.retryable, progress: j.progress,
            retry: j.retryable ? () => _action(() => dz.retry(j)) : null,
            cancel: (identical(j, dz.active) && !dz.uploading) || j.state == MobileDeezerState.queued ? () => _action(() => dz.cancel(j)) : null,
            remove: !identical(j, dz.active) && j.state != MobileDeezerState.queued ? () => _action(() => dz.remove(j)) : null)),
      ]..sort((a, b) => a.priority.compareTo(b.priority));
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SegmentedButton<bool>(
          segments: [const ButtonSegment(value: false, label: Text('Поиск')), ButtonSegment(value: true, label: Text('Очередь · $pending'))],
          selected: {queue}, onSelectionChanged: (v) => setState(() { queue = v.first; message = null; })),
        const SizedBox(height: 12),
        if (message != null) Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(message!, style: const TextStyle(color: C.muted))),
        if (!queue) _searchBody() else ...[
          if (yJobs.any((j) => j.state == MobileDownloadState.interrupted) || dJobs.any((j) => j.state == MobileDeezerState.interrupted))
            TextButton.icon(icon: const Icon(Icons.refresh_rounded), label: const Text('Повторить прерванные'),
              onPressed: () => _action(() async {
                for (final j in yJobs.where((j) => j.state == MobileDownloadState.interrupted)) { await yt.retry(j); }
                for (final j in dJobs.where((j) => j.state == MobileDeezerState.interrupted)) { await dz.retry(j); }
              })),
          if (s.library.uploadQueue.count > 0) Row(children: [
            Expanded(child: Text('Ожидают Google Drive: ${s.library.uploadQueue.count}')),
            TextButton(onPressed: s.library.uploadQueue.retrying ? null : () => _action(() => s.library.retryPendingUploads(manual: true)), child: const Text('Повторить')),
          ]),
          if (cards.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 20),
            child: Text('Очередь пуста', textAlign: TextAlign.center, style: TextStyle(color: C.muted))),
          for (final card in cards.take(queueLimit)) card.widget,
          if (cards.length > queueLimit) TextButton(onPressed: () => setState(() => queueLimit += 30), child: const Text('Показать ещё')),
          const SizedBox(height: 8),
          const Text('Можно закрыть шторку: загрузка продолжится, пока работает Cavey. После остановки процесса повторите прерванные задания.',
            style: TextStyle(color: C.muted, fontSize: 12)),
        ],
      ]);
    });
}
