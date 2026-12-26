part of 'mobile_home.dart';

const _collectionSortLabels = <MobileTrackSort, String>{
  MobileTrackSort.added: 'Дата добавления',
  MobileTrackSort.title: 'Название',
  MobileTrackSort.artist: 'Исполнитель',
  MobileTrackSort.album: 'Альбом',
  MobileTrackSort.year: 'Год',
  MobileTrackSort.duration: 'Длительность',
};

/// Shared track section on albums, playlists and favourites. Selection never
/// changes the saved layout, and actions operate on the currently visible IDs.
class _CollectionTrackSection extends StatefulWidget {
  const _CollectionTrackSection({required this.services, required this.tracks, required this.liked, required this.onPlay});
  final MobileServices services;
  final List<Track> tracks;
  final bool liked;
  final void Function(List<Track>, int) onPlay;
  @override
  State<_CollectionTrackSection> createState() => _CollectionTrackSectionState();
}

class _CollectionTrackSectionState extends State<_CollectionTrackSection> {
  final search = TextEditingController();
  final selected = <String>{};
  String query = '', artist = '', year = '';
  bool selection = false, reverse = false, offline = false, onlyLiked = false;
  MobileTrackSort? sort;
  late bool grid;
  MobileServices get s => widget.services;
  String get pref => widget.liked ? 'mobile.liked' : 'mobile.collection';

  @override
  void initState() {
    super.initState();
    grid = s.settings.viewOf('$pref.grid', '0') == '1';
    final value = s.settings.viewOf('$pref.sort', widget.liked ? 'added' : 'original');
    sort = MobileTrackSort.values.where((v) => v.name == value).firstOrNull;
    reverse = s.settings.viewOf('$pref.reverse', '0') == '1';
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void select(Track t) {
    HapticFeedback.selectionClick();
    setState(() {
      selection = true;
      if (!selected.add(t.id)) selected.remove(t.id);
    });
  }

  List<Track> filtered() {
    final lib = s.library;
    final input = widget.tracks.where((t) => !offline || s.cache.has(t.id));
    return filterMobileTracks(input, tags: lib.myTags, query: query, artist: artist, year: year,
      likedOnly: onlyLiked, isLiked: lib.isLiked, sort: sort ?? MobileTrackSort.added,
      preserveOrder: sort == null, reverse: reverse,
      addedAt: widget.liked ? lib.likedAtOf : null);
  }

  Future<void> chooseTag() async {
    final tags = s.library.myTags.all;
    final name = await showDialog<String>(context: context, builder: (d) => SimpleDialog(
      title: const Text('Мои теги'),
      children: [
        if (tags.isEmpty) const Padding(padding: EdgeInsets.all(18), child: Text('Пока нет тегов')),
        if (tags.isNotEmpty) SizedBox(width: 300, height: 280, child: ListView.builder(
          itemCount: tags.length, itemBuilder: (_, i) => ListTile(title: Text('#${tags[i].name}'),
            onTap: () => Navigator.pop(d, tags[i].name)),
        )),
      ],
    ));
    if (!mounted || name == null) return;
    search.text = '${search.text.trim()} #$name'.trim();
    setState(() { query = search.text; selected.clear(); });
  }

  Future<void> filters() async {
    final a = TextEditingController(text: artist);
    final y = TextEditingController(text: year);
    var order = sort, rev = reverse, isGrid = grid, cached = offline, liked = onlyLiked;
    try {
      final nav = Navigator.of(context, rootNavigator: true);
      final route = DialogRoute<bool>(context: context, builder: (d) => StatefulBuilder(builder: (_, update) => AlertDialog(
        title: const Text('Вид, сортировка и фильтры'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButton<String>(isExpanded: true, value: order?.name ?? 'original',
            items: [const DropdownMenuItem(value: 'original', child: Text('Порядок коллекции')),
              for (final e in _collectionSortLabels.entries) DropdownMenuItem(value: e.key.name, child: Text(e.value))],
            onChanged: (v) => update(() => order = MobileTrackSort.values.where((e) => e.name == v).firstOrNull)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Обратный порядок'), value: rev, onChanged: (v) => update(() => rev = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Сетка'), value: isGrid, onChanged: (v) => update(() => isGrid = v)),
          TextField(controller: a, decoration: const InputDecoration(labelText: 'Исполнитель')),
          TextField(controller: y, decoration: const InputDecoration(labelText: 'Год'), keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)]),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Только скачанные'), value: cached, onChanged: (v) => update(() => cached = v)),
          if (!widget.liked) SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Только любимые'), value: liked, onChanged: (v) => update(() => liked = v)),
        ])),
        actions: [
          TextButton(onPressed: () => update(() { a.clear(); y.clear(); cached = false; liked = false; rev = false; order = widget.liked ? MobileTrackSort.added : null; }), child: const Text('Сбросить')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Применить')),
        ],
      )));
      final result = await nav.push(route);
      await route.completed;
      if (!mounted || result != true) return;
      setState(() { artist = a.text.trim(); year = y.text.trim(); sort = order; reverse = rev; grid = isGrid; offline = cached; onlyLiked = liked; selected.clear(); });
      s.settings.view['$pref.grid'] = grid ? '1' : '0';
      s.settings.view['$pref.sort'] = sort?.name ?? 'original';
      s.settings.view['$pref.reverse'] = reverse ? '1' : '0';
      unawaited(s.library.saveSettings());
    } finally { a.dispose(); y.dispose(); }
  }

  void notify(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  Future<void> bulk(String action, List<Track> list) async {
    final items = list.where((t) => selected.contains(t.id)).toList();
    if (items.isEmpty) return;
    final ids = items.map((t) => t.id).toList();
    switch (action) {
      case 'offline': await s.cache.setTracksOffline(ids, true); break;
      case 'removeOffline': await s.cache.setTracksOffline(ids, false); break;
      case 'queue': for (final t in items) { s.player.addToQueue(t); } break;
      case 'playlist':
        final lib = s.library;
        final pl = await showDialog<Playlist>(context: context, builder: (d) => SimpleDialog(
          title: const Text('Добавить в плейлист'),
          children: [for (final p in lib.visiblePlaylists.where((p) => p.by.isEmpty || p.by == lib.me))
            SimpleDialogOption(onPressed: () => Navigator.pop(d, p), child: Text(p.name))],
        ));
        if (!mounted || pl == null) return;
        lib.addToPlaylist(pl.id, ids);
        break;
    }
    if (mounted) { setState(() { selection = false; selected.clear(); }); notify('Готово'); }
  }

  @override
  Widget build(BuildContext context) {
    final list = filtered();
    selected.retainAll(list.map((t) => t.id).toSet());
    final active = artist.isNotEmpty || year.isNotEmpty || offline || onlyLiked;
    final all = list.isNotEmpty && list.every((t) => selected.contains(t.id));
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(16, 6, 8, 8), child: Column(children: [
        Row(children: [
          Expanded(child: TextField(controller: search, onChanged: (v) => setState(() { query = v; selected.clear(); }),
            decoration: InputDecoration(hintText: 'Поиск по песням и #тегам', isDense: true,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: query.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded), tooltip: 'Очистить', onPressed: () {
                search.clear(); setState(() { query = ''; selected.clear(); });
              })))),
          IconButton(tooltip: 'Теги', icon: const Icon(Icons.tag_rounded), onPressed: chooseTag),
          IconButton(tooltip: 'Вид, сортировка и фильтры', icon: Icon(Icons.tune_rounded, color: active ? C.accent : C.text), onPressed: filters),
        ]),
        Row(children: [
          Expanded(child: Text(selection ? 'Выбрано: ${selected.length}' : '${list.length} треков', style: const TextStyle(color: C.muted, fontSize: 13))),
          if (selection) ...[
            TextButton(onPressed: () => setState(() { if (all) { selected.clear(); } else { selected.addAll(list.map((t) => t.id)); } }), child: Text(all ? 'Снять выбор' : 'Выбрать все')),
            IconButton(tooltip: 'Закончить выделение', icon: const Icon(Icons.close_rounded), onPressed: () => setState(() { selection = false; selected.clear(); })),
          ],
        ]),
        if (selection) Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
          IconButton(tooltip: 'Скачать', icon: const Icon(Icons.download_rounded), onPressed: selected.isEmpty ? null : () => bulk('offline', list)),
          IconButton(tooltip: 'В плейлист', icon: const Icon(Icons.playlist_add_rounded), onPressed: selected.isEmpty || s.library.me == null ? null : () => bulk('playlist', list)),
          IconButton(tooltip: 'В очередь', icon: const Icon(Icons.queue_music_rounded), onPressed: selected.isEmpty ? null : () => bulk('queue', list)),
          IconButton(tooltip: 'Убрать офлайн-загрузки', icon: const Icon(Icons.download_done_rounded), onPressed: selected.isEmpty ? null : () => bulk('removeOffline', list)),
        ]),
      ]))),
      if (list.isEmpty && widget.tracks.isNotEmpty) const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(20), child: Center(child: Text('Ничего не найдено')))),
      if (grid)
        SliverPadding(padding: const EdgeInsets.symmetric(horizontal: 16), sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 158, childAspectRatio: .75, mainAxisSpacing: 10, crossAxisSpacing: 10),
          itemCount: list.length, itemBuilder: (_, i) {
            final t = list[i];
            return InkWell(onTap: () => selection ? select(t) : widget.onPlay(list, i), onLongPress: () => select(t),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: LayoutBuilder(builder: (_, box) => Stack(children: [
                  TrackCover(services: s, track: t, size: math.min(box.maxWidth, box.maxHeight), radius: 8),
                  if (selection) Positioned(top: 0, right: 0, child: Checkbox(value: selected.contains(t.id), onChanged: (_) => select(t))),
                ]))),
                Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
              ]));
          },
        ))
      else SliverList.builder(itemCount: list.length, itemBuilder: (_, i) {
        final t = list[i];
        return _CollectionTrackRow(services: s, track: t, selecting: selection, selected: selected.contains(t.id),
          onSelect: () => select(t), onPlay: () => widget.onPlay(list, i), onToast: notify);
      }),
    ]);
  }
}

class _CollectionTrackRow extends StatelessWidget {
  const _CollectionTrackRow({required this.services, required this.track, required this.selecting, required this.selected,
    required this.onSelect, required this.onPlay, required this.onToast});
  final MobileServices services;
  final Track track;
  final bool selecting, selected;
  final VoidCallback onSelect, onPlay;
  final void Function(String) onToast;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(animation: Listenable.merge([services.player, services.cache]), builder: (_, __) {
    final playing = services.player.current?.id == track.id;
    final ready = services.cache.isTrackOffline(track.id) && services.cache.has(track.id);
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      leading: TrackCover(services: services, track: track, size: 44, radius: 7),
      title: Row(children: [
        Flexible(child: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: FontWeight.w600, color: playing ? C.accent : C.text))),
        if (ready) Padding(padding: const EdgeInsets.only(left: 5), child: Icon(Icons.check_circle_rounded, color: C.accent, size: 14)),
      ]),
      subtitle: Text(track.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
      selected: selected,
      onTap: selecting ? onSelect : onPlay,
      onLongPress: onSelect,
      trailing: selecting ? Checkbox(value: selected, onChanged: (_) => onSelect()) : Row(mainAxisSize: MainAxisSize.min, children: [
        if ((track.durationMs ?? 0) > 0) Text(_PlayerSheetState.time(Duration(milliseconds: track.durationMs!)), style: const TextStyle(fontSize: 12, color: C.muted)),
        IconButton(tooltip: 'Ещё', icon: const Icon(Icons.more_horiz_rounded), onPressed: () => showTrackMenu(context, services, track, onToast: onToast)),
      ]),
    );
  });
}
