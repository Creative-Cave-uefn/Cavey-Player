part of 'mobile_hub.dart';

const _trackSortLabels = <MobileTrackSort, String>{
  MobileTrackSort.added: 'Недавно добавленные',
  MobileTrackSort.title: 'Название',
  MobileTrackSort.artist: 'Исполнитель',
  MobileTrackSort.album: 'Альбом',
  MobileTrackSort.year: 'Год',
  MobileTrackSort.duration: 'Длительность',
};

class SongsPage extends StatefulWidget {
  const SongsPage({super.key, required this.services, this.title = 'Песни',
    this.trackIds, this.initialSelection = false});
  final MobileServices services;
  final String title;
  final Set<String>? trackIds;
  final bool initialSelection;

  @override
  State<SongsPage> createState() => _SongsPageState();
}

class _SongsPageState extends State<SongsPage> {
  final _search = TextEditingController();
  final _selected = <String>{};
  Timer? _debounce;
  String _query = '', _artist = '', _year = '';
  bool _liked = false, _reverse = false, _selecting = false, _busy = false;
  MobileTrackSort _sort = MobileTrackSort.added;
  int _revision = -1;
  int _layout = 0;
  double _gridSize = 140;
  Object? _filterKey;
  List<Track> _filtered = const [];
  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final saved = s.settings.viewOf('mobile.songs.sort', 'added');
    _sort = MobileTrackSort.values.firstWhere((v) => v.name == saved, orElse: () => MobileTrackSort.added);
    _reverse = s.settings.viewOf('mobile.songs.reverse', '0') == '1';
    _selecting = widget.initialSelection;
    _layout = int.tryParse(s.settings.viewOf('mobile.songs.layout', '0'))?.clamp(0, 2).toInt() ?? 0;
    _gridSize = double.tryParse(s.settings.viewOf('mobile.songs.gridSize', '140'))?.clamp(96.0, 220.0).toDouble() ?? 140;
    s.library.addListener(_libraryChanged);
  }

  void _libraryChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    s.library.removeListener(_libraryChanged);
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  List<Track> _results() {
    final lib = s.library;
    final key = (_query, _artist, _year, _liked, _sort, _reverse);
    if (_revision == lib.revision && _filterKey == key) return _filtered;
    _revision = lib.revision;
    _filterKey = key;
    final restricted = widget.trackIds;
    final ids = restricted == null ? null : restricted.map(lib.data.resolve).toSet();
    _filtered = filterMobileTracks(
      lib.allTracks.where((t) => ids == null || ids.contains(t.id)),
      tags: lib.myTags, query: _query, artist: _artist, year: _year,
      likedOnly: _liked, isLiked: lib.isLiked, sort: _sort, reverse: _reverse,
    );
    _selected.retainAll(_filtered.map((t) => t.id).toSet());
    return _filtered;
  }

  void _searchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 140), () {
      if (mounted) setState(() { _query = value; _selected.clear(); });
    });
  }

  void _select(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      _selecting = true;
      if (!_selected.add(id)) _selected.remove(id);
    });
  }

  void _stopSelecting() => setState(() { _selecting = false; _selected.clear(); });

  Future<void> _saveSort() async {
    s.settings.view['mobile.songs.layout'] = '$_layout';
    s.settings.view['mobile.songs.gridSize'] = '$_gridSize';
    s.settings.view['mobile.songs.sort'] = _sort.name;
    s.settings.view['mobile.songs.reverse'] = _reverse ? '1' : '0';
    try {
      await s.library.saveSettings();
    } catch (e) {
      if (mounted) toast(context, 'Не удалось сохранить сортировку');
    }
  }

  Future<T?> _dialog<T>(WidgetBuilder builder) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(context: context, builder: builder);
    final value = await navigator.push(route);
    await route.completed;
    return value;
  }

  Future<void> _filters() async {
    final artist = TextEditingController(text: _artist);
    final year = TextEditingController(text: _year);
    var liked = _liked;
    try {
      final result = await _dialog<(String, String, bool)>( (d) => StatefulBuilder(builder: (_, update) => AlertDialog(
          backgroundColor: C.panel,
          title: const Text('Фильтры'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: artist, decoration: const InputDecoration(labelText: 'Исполнитель')),
            const SizedBox(height: 12),
            TextField(controller: year, keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
              decoration: const InputDecoration(labelText: 'Год')),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Только любимое'),
              value: liked, onChanged: (v) => update(() => liked = v)),
            const Text('Теги можно указать в поиске: #тег, -#тег, #один|#другой.',
              style: TextStyle(color: C.muted, fontSize: 13)),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, ('', '', false)), child: const Text('Сбросить')),
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(d, (artist.text.trim(), year.text.trim(), liked)),
              child: const Text('Применить')),
          ],
        )),
      );
      if (mounted && result != null) setState(() {
        _artist = result.$1;
        _year = result.$2;
        _liked = result.$3;
        _selected.clear();
      });
    } finally { artist.dispose(); year.dispose(); }
  }

  Future<void> _chooseTag() async {
    final tags = s.library.myTags.all;
    final tag = await _dialog<String>( (d) => SimpleDialog(
        backgroundColor: C.panel,
        title: const Text('Мои теги'),
        children: [
          if (tags.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Пока нет тегов')),
          SizedBox(width: 320, height: 280, child: ListView.builder(
            itemCount: tags.length,
            itemBuilder: (_, i) => ListTile(title: Text('#${tags[i].name}'),
              onTap: () => Navigator.pop(d, tags[i].name)),
          )),
        ],
      ),
    );
    if (!mounted || tag == null) return;
    _debounce?.cancel();
    _search.text = '${_search.text.trim()} #$tag'.trim();
    setState(() { _query = _search.text; _selected.clear(); });
  }

  List<Track> _picked() => _results().where((t) => _selected.contains(t.id)).toList();

  Future<void> _playlist(List<String> ids) async {
    final lib = s.library;
    final editable = lib.visiblePlaylists.where((p) => p.by.isEmpty || p.by == lib.me).toList();
    final name = TextEditingController();
    try {
      final choice = await _dialog<String>( (d) => SimpleDialog(
        backgroundColor: C.panel,
        title: const Text('Добавить в плейлист'),
        children: [
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Row(children: [
            Expanded(child: TextField(controller: name, decoration: const InputDecoration(hintText: 'Новый плейлист'))),
            IconButton(tooltip: 'Создать', icon: const Icon(Icons.add_rounded), onPressed: () {
              if (name.text.trim().isNotEmpty) Navigator.pop(d, '');
            }),
          ])),
          SizedBox(width: 320, height: 260, child: ListView.builder(
            itemCount: editable.length,
            itemBuilder: (_, i) => ListTile(title: Text(editable[i].name),
              onTap: () => Navigator.pop(d, editable[i].id)),
          )),
        ],
      ));
      if (!mounted || choice == null || lib.me == null) return;
      final valid = ids.where((id) => lib.data.tracks[id] != null && !lib.data.hidden.contains(id)).toList();
      if (valid.isEmpty) return;
      if (choice.isEmpty) {
        lib.createPlaylist(name.text.trim(), valid);
      } else {
        final p = lib.playlist(choice);
        if (p == null || (p.by.isNotEmpty && p.by != lib.me)) return;
        final existing = lib.playlistTracks(p.id).map((t) => t.id).toSet();
        final fresh = valid.where((id) => !existing.contains(id)).toList();
        if (fresh.isNotEmpty) lib.addToPlaylist(p.id, fresh);
      }
      if (mounted) toast(context, 'Плейлист обновлён');
    } finally { name.dispose(); }
  }

  Future<void> _tags(List<String> ids) async {
    final input = TextEditingController();
    var remove = false;
    try {
      final result = await _dialog<(String, bool)>( (d) =>
        StatefulBuilder(builder: (_, update) => AlertDialog(
          backgroundColor: C.panel,
          title: const Text('Теги выбранных треков'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: input, decoration: const InputDecoration(labelText: 'Теги через пробел или запятую')),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Снять указанные теги'),
              value: remove, onChanged: (v) => update(() => remove = v)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(d, (input.text, remove)), child: const Text('Применить')),
          ],
        )),
      );
      if (!mounted || result == null || s.library.me == null) return;
      final names = splitTagNames(result.$1);
      final tags = result.$2
          ? [for (final n in names) if (s.library.myTags.idOfName(n) != null) s.library.myTags.idOfName(n)!]
          : s.library.ensureTags(names);
      s.library.setTagsOn(ids.where((id) => s.library.data.tracks[id] != null && !s.library.data.hidden.contains(id)),
        {for (final id in tags) id: !result.$2});
      if (mounted) toast(context, 'Теги обновлены');
    } finally { input.dispose(); }
  }

  Future<void> _metadata(List<Track> tracks) async {
    final one = tracks.length == 1 ? tracks.first : null;
    final controllers = <String, TextEditingController>{
      if (one != null) 't': TextEditingController(text: one.title),
      'a': TextEditingController(text: one?.artist ?? ''),
      'al': TextEditingController(text: one?.album ?? ''),
      'aa': TextEditingController(text: one?.albumArtist ?? ''),
      'y': TextEditingController(text: one?.year ?? ''),
    };
    const labels = {'t': 'Название', 'a': 'Исполнитель', 'al': 'Альбом', 'aa': 'Исполнитель альбома', 'y': 'Год'};
    final checked = <String>{};
    try {
      final fields = await _dialog<Map<String, String>>( (d) =>
        StatefulBuilder(builder: (_, update) => AlertDialog(
          backgroundColor: C.panel,
          title: const Text('Изменить метаданные'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Треков: ${tracks.length}. Изменятся только отмеченные поля.',
              style: const TextStyle(color: C.muted, fontSize: 13)),
            for (final e in controllers.entries)
              Row(children: [
                Checkbox(value: checked.contains(e.key), onChanged: (on) => update(() {
                  if (on == true) { checked.add(e.key); } else { checked.remove(e.key); }
                })),
                Expanded(child: TextField(controller: e.value, enabled: checked.contains(e.key),
                  keyboardType: e.key == 'y' ? TextInputType.number : TextInputType.text,
                  inputFormatters: e.key == 'y'
                      ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)] : null,
                  decoration: InputDecoration(labelText: labels[e.key]))),
              ]),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
            FilledButton(onPressed: checked.isEmpty || (checked.contains('t') && controllers['t']!.text.trim().isEmpty)
                ? null : () {
                  final values = {for (final key in checked) key: controllers[key]!.text.trim()};
                  if (values['t'] == '') return;
                  Navigator.pop(d, values);
                }, child: const Text('Сохранить')),
          ],
        )),
      );
      if (!mounted || fields == null || fields.isEmpty || s.library.me == null) return;
      final ids = tracks.map((t) => t.id).where((id) => s.library.data.tracks[id] != null && !s.library.data.hidden.contains(id));
      s.library.editTracks(ids, fields, label: 'Метаданные выбранных треков');
      if (mounted) toast(context, 'Метаданные обновлены');
    } finally { for (final c in controllers.values) c.dispose(); }
  }

  Future<void> _bulk(String action) async {
    if (_busy) return;
    final tracks = _picked();
    final ids = tracks.map((t) => t.id).toList();
    if (ids.isEmpty) return;
    setState(() => _busy = true);
    try {
      switch (action) {
        case 'download':
          await s.cache.setTracksOffline(ids, true);
          if (mounted) toast(context, 'Добавлено в очередь загрузки: ${ids.length}');
          break;
        case 'undownload':
          await s.cache.setTracksOffline(ids, false);
          if (mounted) toast(context, 'Снята отметка офлайн');
          break;
        case 'like':
        case 'unlike':
          s.library.setLikes(ids, action == 'like');
          break;
        case 'queue':
          if (s.player.current == null) {
            if (mounted) await playTracks(context, s, tracks, 0);
          } else {
            for (final t in tracks) s.player.addToQueue(t);
          }
          break;
        case 'playlist': await _playlist(ids); break;
        case 'tags': await _tags(ids); break;
        case 'metadata': await _metadata(tracks); break;
      }
    } catch (e) {
      if (mounted) toast(context, 'Не удалось выполнить действие: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _bulkAction(IconData icon, String label, VoidCallback? tap) => Expanded(child: InkWell(onTap: tap, child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon, color: tap == null ? C.faint : C.text), const SizedBox(height: 4), Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: tap == null ? C.faint : C.text))]))));

  @override
  Widget build(BuildContext context) {
    final list = _results();
    final filtered = _artist.isNotEmpty || _year.isNotEmpty || _liked;
    final signedIn = s.library.me != null;
    final allSelected = list.isNotEmpty && _selected.length == list.length;
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) { if (!didPop && _selecting) _stopSelecting(); },
      child: SubPage(
        services: s, title: _selecting ? 'Выбрано: ${_selected.length}' : widget.title,
        actions: _selecting ? [
          IconButton(tooltip: allSelected ? 'Снять выделение' : 'Выбрать все показанные',
            icon: Icon(allSelected ? Icons.deselect_rounded : Icons.select_all_rounded),
            onPressed: () => setState(() {
              if (allSelected) { _selected.clear(); } else { _selected.addAll(list.map((t) => t.id)); }
            })),
          IconButton(tooltip: 'Завершить выделение', icon: const Icon(Icons.close_rounded), onPressed: _stopSelecting),
        ] : [
          IconButton(tooltip: 'Выбрать треки', icon: const Icon(Icons.checklist_rounded), onPressed: () => setState(() => _selecting = true)),
          PopupMenuButton<MobileTrackSort>(
            tooltip: 'Сортировка', icon: const Icon(Icons.sort_rounded), initialValue: _sort,
            onSelected: (v) { setState(() => _sort = v); unawaited(_saveSort()); },
            itemBuilder: (_) => [for (final e in _trackSortLabels.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
          ),
        ],
        child: Column(children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 6, 12, 4), child: Row(children: [
            Expanded(child: TextField(controller: _search, onChanged: _searchChanged,
              decoration: InputDecoration(hintText: 'Поиск по песням и #тегам', isDense: true,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: IconButton(tooltip: 'Очистить', onPressed: () {
                  _debounce?.cancel(); _search.clear();
                  setState(() { _query = ''; _selected.clear(); });
                }, icon: const Icon(Icons.close_rounded))))),
            IconButton(tooltip: 'Фильтры', icon: Icon(Icons.tune_rounded, color: filtered ? C.accent : C.text), onPressed: _filters),
          ])),
          if (filtered) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Align(alignment: Alignment.centerLeft, child: Wrap(spacing: 6, runSpacing: 4, children: [
            if (_artist.isNotEmpty) InputChip(label: Text(_artist), onDeleted: () => setState(() { _artist = ''; _selected.clear(); })),
            if (_year.isNotEmpty) InputChip(label: Text(_year), onDeleted: () => setState(() { _year = ''; _selected.clear(); })),
            if (_liked) InputChip(label: const Text('Любимое'), onDeleted: () => setState(() { _liked = false; _selected.clear(); })),
          ]))),
          Padding(padding: const EdgeInsets.fromLTRB(18, 0, 8, 4), child: Row(children: [
            Expanded(child: Text('${list.length} треков', style: const TextStyle(color: C.muted, fontSize: 13))),
            TextButton.icon(onPressed: _chooseTag, icon: const Icon(Icons.tag_rounded, size: 18), label: const Text('Теги')),
            if (!_selecting) PopupMenuButton<int>(tooltip: 'Вид', icon: Icon(_layout == 2 ? Icons.grid_view_rounded : Icons.view_list_rounded), initialValue: _layout,
              onSelected: (v) { setState(() => _layout = v); unawaited(_saveSort()); }, itemBuilder: (_) => const [PopupMenuItem(value: 0, child: Text('Список')), PopupMenuItem(value: 1, child: Text('Компактно')), PopupMenuItem(value: 2, child: Text('Сетка'))]),
            IconButton(tooltip: 'Изменить направление сортировки',
              icon: Icon(_reverse ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded),
              onPressed: () { setState(() => _reverse = !_reverse); unawaited(_saveSort()); }),
          ])),
          if (!_selecting && _layout == 2) Row(children: [const SizedBox(width: 16), const Icon(Icons.photo_size_select_small_rounded, color: C.muted), Expanded(child: Slider(value: _gridSize, min: 96, max: 220, divisions: 4, onChanged: (v) => setState(() => _gridSize = v), onChangeEnd: (_) => unawaited(_saveSort()))), const Icon(Icons.photo_size_select_large_rounded, color: C.muted), const SizedBox(width: 16)]),
          if (list.isEmpty) const Expanded(child: Center(child: Text('Ничего не найдено', style: TextStyle(color: C.muted))))
          else if (_layout == 2) Expanded(child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: _gridSize, childAspectRatio: .77, crossAxisSpacing: 10, mainAxisSpacing: 10),
            itemCount: list.length, itemBuilder: (_, i) {
              final t = list[i];
              return InkWell(borderRadius: BorderRadius.circular(12), onTap: () => _selecting ? _select(t.id) : playTracks(context, s, list, i),
                onLongPress: () => _select(t.id),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: LayoutBuilder(builder: (_, box) => Stack(children: [
                    TrackCover(services: s, track: t, size: math.min(box.maxWidth, box.maxHeight), radius: 8),
                    if (_selecting) Positioned(top: 0, right: 0, child: Checkbox(value: _selected.contains(t.id), onChanged: (_) => _select(t.id))),
                  ]))),
                  Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: C.muted)),
                ]));
            },
          )) else Expanded(child: ListView.builder(
            cacheExtent: kCoverLookahead, itemCount: list.length,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemBuilder: (_, i) {
              final t = list[i];
              if (_selecting) return ListTile(key: ValueKey('select:${t.id}'),
                leading: TrackCover(services: s, track: t, size: 44),
                title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis),
                selected: _selected.contains(t.id),
                trailing: Checkbox(value: _selected.contains(t.id), onChanged: (_) => _select(t.id)),
                onTap: () => _select(t.id));
              if (_layout == 1) return ListTile(dense: true, visualDensity: VisualDensity.compact, leading: TrackCover(services: s, track: t, size: 36), title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(t.displayArtist, maxLines: 1, overflow: TextOverflow.ellipsis), onTap: () => playTracks(context, s, list, i), onLongPress: () => _select(t.id), trailing: IconButton(tooltip: 'Ещё', icon: const Icon(Icons.more_horiz_rounded), onPressed: () => showTrackMenu(context, s, t)));
              return AnimatedBuilder(key: ValueKey(t.id), animation: s.cache,
                builder: (_, __) => TrackTile(services: s, track: t,
                  onTap: () => playTracks(context, s, list, i),
                  onLongPress: () => _select(t.id), onToast: (m) => toast(context, m)));
            },
          )),
          if (_selecting) SafeArea(top: false, child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: Glass(radius: 16, color: C.panel, child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _bulkAction(Icons.download_rounded, 'Скачать', _busy || _selected.isEmpty ? null : () => _bulk('download')),
              _bulkAction(Icons.playlist_add_rounded, 'Плейлист', _busy || _selected.isEmpty || !signedIn ? null : () => _bulk('playlist')),
              _bulkAction(Icons.queue_music_rounded, 'В очередь', _busy || _selected.isEmpty ? null : () => _bulk('queue')),
              PopupMenuButton<String>(tooltip: 'Действия', enabled: !_busy && _selected.isNotEmpty,
                onSelected: _bulk,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'undownload', child: Text('Убрать офлайн-загрузки')),
                  if (signedIn) ...const [
                    PopupMenuItem(value: 'like', child: Text('В любимое')),
                    PopupMenuItem(value: 'unlike', child: Text('Убрать из любимого')),
                    PopupMenuItem(value: 'tags', child: Text('Изменить теги')),
                    PopupMenuItem(value: 'metadata', child: Text('Метаданные')),
                  ],
                ]),
            ])),
          )),
        ]),
      ),
    );
  }
}
