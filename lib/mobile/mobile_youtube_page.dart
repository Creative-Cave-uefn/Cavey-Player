import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/deezer_catalog_link.dart';
import '../core/deezer_mobile_download.dart';
import '../core/web_info.dart';
import '../mobile_main.dart';
import '../ui/theme.dart';
import 'mobile_download_job.dart';
import 'mobile_kit.dart';
import 'mobile_pages.dart';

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
    this.initialQueue = false, this.bounded = false, this.controlledSource = false, this.initialTracks = const []});
  final List<WebTrack> initialTracks;
  final MobileServices services;
  final String initialInput;
  final String? initialFolder;
  final bool initialDeezer, externalFolder, initialQueue, bounded, controlledSource;

  @override
  State<MobileDownloadPanel> createState() => _MobileDownloadPanelState();
}

class _DownloadDraft {
  const _DownloadDraft({required this.key, required this.input, required this.deezer, required this.videos, required this.tracks,
    required this.albums, required this.catalog, required this.selectedVideos, required this.selectedTracks});
  final String key, input;
  final bool deezer;
  final List<MobileYoutubeEntry> videos;
  final List<WebTrack> tracks;
  final List<WebAlbum> albums;
  final WebTrack? catalog;
  final Set<String> selectedVideos;
  final Set<int> selectedTracks;
}
final _drafts = Expando<_DownloadDraft>();
String _draftKey(MobileServices s) => '${s.settings.hubId}|${s.library.me}';
bool lastDownloadDeezer(MobileServices s) {
  final draft = _drafts[s];
  return draft == null || draft.key != _draftKey(s) ? true : draft.deezer;
}

class _MobileDownloadPanelState extends State<MobileDownloadPanel> {
  late final TextEditingController input = TextEditingController(text: widget.initialInput);
  late final String _ownerKey;
  late bool deezer = widget.initialDeezer;
  late bool queue = widget.initialQueue;
  bool searching = false, addToLibrary = true, showHistory = false;
  String? folder, message;
  List<MobileYoutubeEntry> videos = [];
  List<WebTrack> tracks = [];
  List<WebAlbum> albums = [];
  WebTrack? catalogTrack;
  final selectedVideos = <String>{};
  final selectedTracks = <int>{};
  int resultLimit = 40, queueLimit = 30;
  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _ownerKey = _draftKey(s);
    final sources = s.library.data.sources;
    final preferred = widget.initialFolder ?? s.settings.viewOf('mobile.uploadFolder', '');
    folder = sources.any((f) => f.id == preferred) ? preferred : sources.firstOrNull?.id;
    addToLibrary = folder != null;
    final draft = _drafts[s];
    if (widget.initialTracks.isNotEmpty) {
      tracks = List.of(widget.initialTracks);
      selectedTracks.addAll(tracks.map((t) => t.id));
    } else if (widget.initialInput.trim().isEmpty && draft != null && draft.key == _ownerKey && draft.deezer == deezer) {
      input.text = draft.input;
      videos = List.of(draft.videos);
      tracks = List.of(draft.tracks);
      albums = List.of(draft.albums);
      catalogTrack = draft.catalog;
      selectedVideos.addAll(draft.selectedVideos);
      selectedTracks.addAll(draft.selectedTracks);
    }
    if (widget.initialInput.trim().isNotEmpty && !queue) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _search(); });
    }
  }

  @override
  void didUpdateWidget(covariant MobileDownloadPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controlledSource && oldWidget.initialDeezer != widget.initialDeezer && !searching) {
      deezer = widget.initialDeezer;
      queue = false;
      _reset();
    }
  }

  @override
  void dispose() {
    if (_ownerKey == _draftKey(s)) {
      _drafts[s] = _DownloadDraft(key: _ownerKey, input: input.text, deezer: deezer,
        videos: List.of(videos), tracks: List.of(tracks), albums: List.of(albums), catalog: catalogTrack,
        selectedVideos: Set.of(selectedVideos), selectedTracks: Set.of(selectedTracks));
    }
    input.dispose();
    s.preview.stop();
    super.dispose();
  }

  String? get destination {
    final sources = s.library.data.sources;
    if (widget.externalFolder) return sources.any((f) => f.id == widget.initialFolder) ? widget.initialFolder : null;
    if (sources.any((f) => f.id == folder)) return folder;
    final saved = s.settings.viewOf('mobile.uploadFolder', '');
    return sources.any((f) => f.id == saved) ? saved : sources.firstOrNull?.id;
  }
  bool get validDestination => !addToLibrary ||
      (destination != null && s.library.data.sources.any((f) => f.id == destination) && s.library.me != null);

  void _reset() {
    videos = []; tracks = []; albums = []; catalogTrack = null;
    selectedVideos.clear(); selectedTracks.clear(); resultLimit = 40; message = null;
  }

  Future<void> _guard(Future<void> Function() task) async {
    if (searching) return;
    setState(() { searching = true; message = null; });
    try { await task(); }
    catch (e) { if (mounted) setState(() => message = e.toString()); }
    finally { if (mounted) setState(() { searching = false; if (widget.controlledSource && deezer != widget.initialDeezer) { deezer = widget.initialDeezer; queue = false; _reset(); } }); }
  }

  Future<void> _search() => _guard(() async {
    final raw = input.text.trim();
    if (raw.isEmpty) return;
    s.preview.stop();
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
        if (mounted) setState(() => catalogTrack = track);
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
    s.preview.stop();
    final (_, found) = await s.web.albumById(album.id);
    if (mounted) setState(() {
      _reset(); tracks = found; message = album.title;
    });
  });

  Future<void> _setArl() async {
    var draft = '';
    final value = await showDialog<String>(context: context, builder: (d) => AlertDialog(
      backgroundColor: C.panel, title: const Text('Deezer ARL'),
      content: TextField(obscureText: true, autocorrect: false, enableSuggestions: false,
        onChanged: (v) => draft = v, decoration: const InputDecoration(labelText: 'ARL аккаунта')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
        TextButton(onPressed: () => Navigator.pop(d, draft.trim()), child: const Text('Сохранить')),
      ]));
    if (value != null && value.isNotEmpty) s.deezerDownload.setArl(value);
  }

  Future<void> _enqueue() => _guard(() async {
    if (_ownerKey != _draftKey(s)) throw StateError('Аккаунт изменился. Откройте загрузки заново');
    if (!validDestination) throw StateError('Выберите доступную папку или сохранение на телефон');
    final target = addToLibrary ? destination : null;
    int count;
    final requested = deezer ? selectedTracks.length : selectedVideos.length;
    if (deezer) {
      if (requested > 200) throw StateError('Выберите не более 200 треков за один раз');
      if (!s.deezerDownload.hasArl) {
        await _setArl();
        if (!mounted || _ownerKey != _draftKey(s) || !s.deezerDownload.hasArl) return;
      }
      count = await s.deezerDownload.enqueueMany(tracks.where((t) => selectedTracks.contains(t.id)),
        uploadFolderId: target, localOnly: !addToLibrary);
    } else {
      count = await s.youtube.enqueue(videos.where((v) => selectedVideos.contains(v.id))
        .map((v) => (url: v.url, title: v.title)), uploadFolderId: target,
        catalogTrack: catalogTrack, channels: {for (final v in videos) v.id: v.channel});
    }
    if (mounted) setState(() {
      if (count > 0) {
        selectedTracks.clear(); selectedVideos.clear(); queue = true;
      }
      message = count == 0 ? 'Уже в очереди или достигнут лимит' : 'Добавлено в очередь: $count из $requested';
    });
  });

  Future<void> _action(Future<void> Function() action) async {
    try { await action(); }
    catch (e) { if (mounted) setState(() => message = e.toString()); }
  }

  void _selectTrack(int id, bool on) => setState(() {
    if (!on) { selectedTracks.remove(id); }
    else if (selectedTracks.length < 200) { selectedTracks.add(id); }
    else { message = 'Не более 200 треков за один раз'; }
  });

  List<Widget> _searchBody() {
    final count = deezer ? selectedTracks.length : selectedVideos.length;
    final total = deezer ? tracks.map((t) => t.id).toSet().length : videos.length;
    final maxSelected = deezer && total > 200 ? 200 : total;
    final allSelected = count == maxSelected;
    return [
      if (!widget.controlledSource) KitSegmented<bool>(values: const [true, false], labels: const ['Deezer', 'YouTube'], value: deezer,
        onChanged: (v) { if (!searching) setState(() { deezer = v; _reset(); }); }),
      const SizedBox(height: 10),
      TextField(controller: input, enabled: !searching, textInputAction: TextInputAction.search,
        onChanged: (_) => setState(_reset), onSubmitted: (_) => _search(),
        decoration: InputDecoration(hintText: deezer ? 'Трек, альбом или ссылка Deezer' : 'Название или ссылка YouTube',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Вставить ссылку', onPressed: searching ? null : () async { final value = (await Clipboard.getData(Clipboard.kTextPlain))?.text; if (!mounted || value == null) return; setState(() { input.text = value.trim(); _reset(); }); }, icon: const Icon(Icons.content_paste_rounded)),
            IconButton(tooltip: 'Найти', onPressed: searching || input.text.trim().isEmpty ? null : () { FocusManager.instance.primaryFocus?.unfocus(); _search(); }, icon: const Icon(Icons.arrow_forward_rounded)),
          ]))),
      if (searching) const LinearProgressIndicator(),
      if (catalogTrack != null && !deezer) ListTile(contentPadding: EdgeInsets.zero,
        leading: NetImage(url: catalogTrack!.cover, size: 52),
        title: Text(catalogTrack!.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text('${catalogTrack!.artist} · каталог Deezer'),
        trailing: const Icon(Icons.music_note_rounded)),
      if (deezer) Row(children: [
        Expanded(child: Text(s.deezerDownload.hasArl ? 'Deezer: аккаунт подключён' : 'Для полного аудио нужен ARL',
          style: const TextStyle(color: C.muted, fontSize: 12))),
        TextButton(onPressed: searching ? null : _setArl, child: const Text('ARL')),
      ]),
      if (total > 0) ...[
        Row(children: [
          Expanded(child: Text('Выбрано $count из $total', style: const TextStyle(color: C.muted))),
          TextButton(onPressed: searching ? null : () => setState(() {
            if (deezer) {
              if (allSelected) { selectedTracks.clear(); }
              else { selectedTracks..clear()..addAll(tracks.map((t) => t.id).toSet().take(maxSelected)); }
            } else {
              if (allSelected) { selectedVideos.clear(); }
              else { selectedVideos.addAll(videos.map((v) => v.id)); }
            }
          }), child: Text(allSelected ? 'Снять выбор' : maxSelected < total ? 'Первые $maxSelected' : 'Выбрать все')),
        ]),
      ],
      if (deezer) ...[
        for (final t in tracks.take(resultLimit)) ListTile(
          key: ValueKey('deezer-${t.id}'),
          contentPadding: EdgeInsets.zero,
          leading: NetImage(url: t.cover, size: 48),
          title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text('${t.artist}${t.seconds > 0 ? " · ${t.seconds ~/ 60}:${(t.seconds % 60).toString().padLeft(2, '0')}" : ""}', maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: searching ? null : () => _selectTrack(t.id, !selectedTracks.contains(t.id)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            DeezerPreviewButton(services: s, track: t),
            Checkbox(value: selectedTracks.contains(t.id), onChanged: searching ? null : (on) => _selectTrack(t.id, on == true)),
          ]),
        ),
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
    ];
  }

  Widget _footer() {
    final count = deezer ? selectedTracks.length : selectedVideos.length;
    final canLibrary = destination != null && s.library.me != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Divider(height: 12),
      KitSegmented<bool>(values: const [false, true], labels: const ['На телефон', 'В библиотеку'],
        value: addToLibrary, onChanged: (v) {
          if (searching) return;
          if (v && !canLibrary) { setState(() => message = 'Нет доступной папки библиотеки'); return; }
          setState(() => addToLibrary = v);
        }),
      const SizedBox(height: 8),
      KitPillButton(icon: Icons.download_rounded, label: 'Скачать · $count', filled: true,
        onTap: searching || count == 0 || !validDestination ? null : _enqueue),
    ]);
  }

  Widget _scrollBody(List<Widget> children, {Widget? footer}) {
    if (!widget.bounded) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...children, if (footer != null) footer]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: ListView.builder(cacheExtent: 250, keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, itemCount: children.length, itemBuilder: (_, i) => children[i])),
      if (footer != null) footer,
    ]);
  }

  Widget _jobCard({required String title, required String artist, required String provider,
    required String status, required bool active, required bool failed, required double progress,
    String cover = '', String sourceTitle = '', VoidCallback? retry, VoidCallback? cancel, VoidCallback? remove}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        NetImage(url: cover, size: 46),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(artist.isEmpty ? provider : '$artist · $provider', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
          if (sourceTitle.isNotEmpty) Text(sourceTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
          Text(status, maxLines: failed ? 3 : 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: failed ? C.danger : C.muted, fontSize: 12)),
          if (active) Padding(padding: const EdgeInsets.only(top: 5), child: LinearProgressIndicator(minHeight: 3, value: progress > 0 ? progress : null)),
        ])),
        if (retry != null) IconButton(tooltip: 'Повторить', onPressed: retry, icon: const Icon(Icons.refresh_rounded)),
        if (cancel != null) IconButton(tooltip: 'Отменить', onPressed: cancel, icon: const Icon(Icons.close_rounded)),
        if (remove != null) IconButton(tooltip: 'Убрать из истории', onPressed: remove, icon: const Icon(Icons.delete_outline_rounded)),
      ]));

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([s.youtube, s.deezerDownload, s.library, s.library.uploadQueue]),
    builder: (_, __) {
      final yt = s.youtube, dz = s.deezerDownload;
      final yJobs = yt.jobs.where((j) => j.owner == (s.library.me ?? '') && j.hub == (s.settings.hubId ?? '')).toList();
      final dJobs = dz.jobs.where(dz.visible).toList();
      final pending = yJobs.where((j) => j.state == MobileDownloadState.queued || identical(j, yt.active)).length +
        dJobs.where((j) => j.state == MobileDeezerState.queued || identical(j, dz.active)).length;
      final cards = <({int priority, int order, Widget Function() build})>[
        for (final j in yJobs) (order: yJobs.indexOf(j), priority: identical(j, yt.active) ? 0 : j.state == MobileDownloadState.queued ? 1 : j.retryable ? 2 : 3,
          build: () => _jobCard(title: j.title.isEmpty ? j.url : j.title, artist: j.artist, cover: j.cover, sourceTitle: j.sourceTitle, provider: 'YouTube',
            status: j.status, active: identical(j, yt.active), failed: j.retryable, progress: j.progress,
            retry: j.retryable ? () => _action(() => yt.retry(j)) : null,
            cancel: (identical(j, yt.active) && !yt.uploading) || j.state == MobileDownloadState.queued ? () => _action(() => yt.cancel(j)) : null,
            remove: !identical(j, yt.active) && j.state != MobileDownloadState.queued ? () => _action(() => yt.remove(j)) : null)),
        for (final j in dJobs) (order: dJobs.indexOf(j), priority: identical(j, dz.active) ? 0 : j.state == MobileDeezerState.queued ? 1 : j.retryable ? 2 : 3,
          build: () => _jobCard(title: j.title, artist: j.artist, cover: j.cover, provider: 'Deezer',
            status: j.status, active: identical(j, dz.active), failed: j.retryable, progress: j.progress,
            retry: j.retryable ? () => _action(() => dz.retry(j)) : null,
            cancel: (identical(j, dz.active) && !dz.uploading) || j.state == MobileDeezerState.queued ? () => _action(() => dz.cancel(j)) : null,
            remove: !identical(j, dz.active) && j.state != MobileDeezerState.queued ? () => _action(() => dz.remove(j)) : null)),
      ]..sort((a, b) {
        final priority = a.priority.compareTo(b.priority);
        return priority != 0 ? priority : a.order.compareTo(b.order);
      });
      final body = <Widget>[
        if (message != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(message!, style: const TextStyle(color: C.muted))),
        if (!queue) ..._searchBody() else ...[
          if (yt.queueError != null) Text(yt.queueError!, style: const TextStyle(color: C.danger)),
          if (dz.queueError != null) Text(dz.queueError!, style: const TextStyle(color: C.danger)),
          if (yJobs.any((j) => j.terminal) || dJobs.any((j) => j.terminal))
            TextButton.icon(icon: const Icon(Icons.cleaning_services_rounded), label: const Text('Очистить завершённые'),
              onPressed: () => _action(() async { await yt.clearFinished(); await dz.clearFinished(); })),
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
          for (final priority in [0, 1, 2]) ...[
            if (cards.any((c) => c.priority == priority)) KitSection(['Активные', 'Ожидают', 'Требуют внимания'][priority]),
            for (final card in cards.where((c) => c.priority == priority)) card.build(),
          ],
          if (cards.any((c) => c.priority == 3)) TextButton(onPressed: () => setState(() => showHistory = !showHistory),
            child: Text('${showHistory ? "Скрыть" : "Показать"} историю · ${cards.where((c) => c.priority == 3).length}')),
          if (showHistory) ...[
            for (final card in cards.where((c) => c.priority == 3).take(queueLimit)) card.build(),
            if (cards.where((c) => c.priority == 3).length > queueLimit) TextButton(onPressed: () => setState(() => queueLimit += 30), child: const Text('Показать ещё')),
          ],
          const SizedBox(height: 8),
          const Text('Можно закрыть шторку: загрузка продолжится, пока работает Cavey. После остановки процесса повторите прерванные задания.',
            style: TextStyle(color: C.muted, fontSize: 12)),
        ],
      ];
      final content = _scrollBody(body, footer: queue || MediaQuery.viewInsetsOf(context).bottom > 0 || (selectedTracks.isEmpty && selectedVideos.isEmpty) ? null : _footer());
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        KitSegmented<bool>(values: const [false, true], labels: ['Поиск', 'Очередь · $pending'], value: queue, onChanged: (v) => setState(() { queue = v; message = null; })),
        const SizedBox(height: 10),
        if (widget.bounded) Expanded(child: content) else content,
      ]);
    });
}
