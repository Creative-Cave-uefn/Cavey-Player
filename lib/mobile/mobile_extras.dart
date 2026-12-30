part of 'mobile_home.dart';

class _SleepTimerPage extends StatefulWidget {
  const _SleepTimerPage({required this.services});
  final MobileServices services;
  @override
  State<_SleepTimerPage> createState() => _SleepTimerPageState();
}

class _SleepTimerPageState extends State<_SleepTimerPage> {
  Timer? _clock;
  bool _visible = false;
  void _updateClock() {
    _clock?.cancel();
    _clock = null;
    if (_visible && widget.services.sleepTimer.active) {
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }
  @override
  void initState() {
    super.initState();
    widget.services.sleepTimer.addListener(_updateClock);
  }
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    _updateClock();
  }
  @override
  void dispose() {
    widget.services.sleepTimer.removeListener(_updateClock);
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final timer = s.sleepTimer;
    return AnimatedBuilder(
      animation: Listenable.merge([timer, s.jam]),
      builder: (_, __) {
        final left = (timer.remaining.inMilliseconds / 1000).ceil();
        final label = '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}';
        return _SettingsScaffold(services: s, title: 'Таймер сна', children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: KitStat(value: timer.active ? label : 'Выкл.',
              label: timer.active ? 'До паузы' : timer.result ?? 'Музыка остановится через выбранное время', accent: timer.active),
          ),
          const KitSection('Остановить через'),
          KitGroup(glass: true, children: [
            for (final minutes in [5, 15, 30, 45, 60, 90])
              KitRow(title: '$minutes мин', leading: const _SettingsIcon(Icons.schedule_rounded),
                onTap: s.jam.active ? null : () => timer.start(Duration(minutes: minutes))),
            if (timer.active)
              KitRow(title: 'Отменить таймер', danger: true, chevron: false, onTap: timer.cancel),
          ], footer: s.jam.active
              ? 'Таймер не прерывает совместное прослушивание.'
              : 'Действует, пока запущен Cavey. После перезапуска приложения таймер сбрасывается.'),
        ]);
      },
    );
  }
}

class _MobileWrappedPage extends StatefulWidget {
  const _MobileWrappedPage({required this.services});
  final MobileServices services;
  @override
  State<_MobileWrappedPage> createState() => _MobileWrappedPageState();
}

class _MobileWrappedPageState extends State<_MobileWrappedPage> {
  late int year;
  late WrappedStats stats;
  List<ScrobbleInput> _scrobbles = const [];

  @override
  void initState() {
    super.initState();
    year = DateTime.now().year;
    stats = _stats();
    unawaited(_loadScrobbles());
  }

  WrappedStats _stats() {
    final s = widget.services;
    final lib = s.library;
    final me = lib.me;
    final members = s.social.members;
    final mine = me == null ? null : members[me];
    ListenLog log(Member m) => ListenLog(m.plays, m.time);
    Track? libTrack(String id) {
      final t = lib.data.tracks[id];
      return t == null || lib.data.hidden.contains(id) ? null : t;
    }
    return computeWrappedWith(year: year,
      me: mine == null ? const ListenLog({}, {}) : log(mine),
      others: {for (final e in members.entries) if (e.key != me) e.key: log(e.value)},
      libTrack: libTrack,
      resolve: lib.data.resolve,
      scrobbles: _scrobbles,
      match: buildLibMatch(lib.data.tracks, lib.data.hidden, lib.data.resolve),
    );
  }

  /// Подтягивает прослушивания Spotify из подвязанного Last.fm за выбранный год
  Future<void> _loadScrobbles() async {
    final sc = await widget.services.lastfm.yearScrobbles(year);
    if (!mounted) return;
    setState(() {
      _scrobbles = [for (final s in sc) (artist: s.artist, title: s.track, album: s.album, uts: s.uts)];
      stats = _stats();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final tracks = [for (final t in stats.topTracks) t.track];
    final currentYear = DateTime.now().year;
    return KitPage(services: s, title: 'Cavey Wrapped', subtitle: 'Итоги прослушиваний',
      onRefresh: () async { await _loadScrobbles(); },
      slivers: [
        SliverToBoxAdapter(child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: KitSegmented<int>(
            values: [currentYear - 1, currentYear],
            labels: ['${currentYear - 1}', '$currentYear'],
            value: year, onChanged: (v) { setState(() { year = v; stats = _stats(); }); unawaited(_loadScrobbles()); },
          ),
        )),
        if (stats.totalMs == 0 && stats.totalPlays == 0)
          const SliverToBoxAdapter(child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('За этот год пока нет данных прослушивания. Потяните вниз, чтобы обновить.', style: TextStyle(color: C.muted)),
          ))
        else ...[
          SliverToBoxAdapter(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: KitStat(value: '${stats.minutes}', label: 'минут музыки', accent: true)),
                const SizedBox(width: 10),
                Expanded(child: KitStat(value: '${stats.totalPlays}', label: 'прослушиваний')),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: KitStat(value: '${stats.daysListened}', label: 'дней с музыкой')),
                const SizedBox(width: 10),
                Expanded(child: KitStat(value: '${stats.uniqueTracks}', label: 'разных треков')),
              ]),
              const SizedBox(height: 20),
              if (stats.enough) Glass(radius: 16, color: C.surface, child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(stats.status.title, style: display(22)),
                  const SizedBox(height: 8),
                  Text(stats.status.text, style: const TextStyle(color: C.muted)),
                ]),
              )),
              const SizedBox(height: 16),
              KitBars(values: [for (final ms in stats.byMonth) ms / 60000],
                labels: const ['Я','Ф','М','А','М','И','И','А','С','О','Н','Д'],
                onTap: (i) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text('${stats.byMonth[i] ~/ 60000} мин'),
                  duration: const Duration(seconds: 1),
                ))),
              if (stats.bestDay != null) ...[
                const SizedBox(height: 12),
                KitStat(value: wrappedDate(stats.bestDay), label: 'Самый музыкальный день · ${formatListened(Duration(milliseconds: stats.bestDayMs))}'),
              ],
            ]),
          )),
          if (tracks.isNotEmpty) ...[
            const SliverToBoxAdapter(child: KitSection('Топ треков')),
            SliverToBoxAdapter(child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FilledButton.icon(onPressed: () => playTracks(context, s, tracks, 0),
                icon: const Icon(Icons.play_arrow_rounded), label: const Text('Слушать топ')),
            )),
            SliverList.builder(itemCount: tracks.length,
              itemBuilder: (_, i) => TrackTile(services: s, track: tracks[i], index: i + 1,
                onTap: () => playTracks(context, s, tracks, i))),
          ],
          if (stats.topArtists.isNotEmpty)
            SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const KitSection('Топ исполнителей'),
              KitGroup(glass: true, children: [
                for (final artist in stats.topArtists.take(5))
                  KitRow(title: artist.name,
                    subtitle: formatListened(Duration(milliseconds: artist.ms)),
                    leading: TrackCover(services: s, track: artist.top, size: 44)),
              ]),
            ])),
          if (stats.topAlbum != null)
            SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const KitSection('Альбом года'),
              KitGroup(glass: true, children: [
                KitRow(title: stats.topAlbum!.title,
                  subtitle: stats.topAlbum!.artist,
                  leading: TrackCover(services: s, track: stats.topAlbum!.sample, size: 44),
                  onTap: () {
                    final album = s.library.albumOf(stats.topAlbum!.sample);
                    if (album != null) Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => CollectionPage(services: s, title: album.title,
                        tracks: album.tracks, cover: album.coverTrack),
                    ));
                  }),
              ]),
            ])),
          if (stats.rank != null || stats.twin != null)
            SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const KitSection('Компания'),
              KitGroup(glass: true, children: [
                if (stats.rank != null)
                  KitRow(title: 'Место по времени', value: '${stats.rank} из ${stats.people}'),
                if (stats.twin != null)
                  KitRow(title: s.library.nameOf(stats.twin!.email),
                    subtitle: 'Музыкальный двойник',
                    leading: MobileAvatar(services: s, email: stats.twin!.email, size: 42),
                    value: '${(stats.twin!.match * 100).round()}%',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => UserPage(services: s, email: stats.twin!.email),
                    ))),
              ]),
            ])),
        ],
      ],
    );
  }
}
