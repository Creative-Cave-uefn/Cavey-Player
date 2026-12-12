part of 'mobile_hub.dart';

/// Generated playlists share the shelf geometry of ordinary albums.
class HomeDiscovery extends StatefulWidget {
  const HomeDiscovery({super.key, required this.services});
  final MobileServices services;
  @override
  State<HomeDiscovery> createState() => _HomeDiscoveryState();
}

class _HomeDiscoveryState extends State<HomeDiscovery> {
  Timer? _refresh;
  MobileServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    s.library.addListener(_schedule);
    s.social.addListener(_schedule);
    _schedule();
    _refresh = Timer.periodic(const Duration(minutes: 2), (_) => _update());
  }

  void _schedule() {
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _update(); });
  }

  Future<void> _update() async {
    if (!mounted || !TickerMode.of(context)) return;
    await s.wave.refreshHomeMixes();
    if (!mounted || !TickerMode.of(context)) return;
    // Enrich genres only after the inexpensive initial snapshot has arrived.
    await s.wave.prepareHomeGenres();
    if (mounted && TickerMode.of(context)) await s.wave.refreshHomeMixes();
  }

  @override
  void dispose() {
    _refresh?.cancel();
    s.library.removeListener(_schedule);
    s.social.removeListener(_schedule);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(animation: s.wave, builder: (_, __) {
    final mixes = s.wave.homeMixes();
    final radios = mixes.where((m) => m.radio).toList();
    final other = mixes.where((m) => !m.radio).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (radios.isNotEmpty) ...[
        ShelfTitle('Рекомендации для тебя', onMore: () => openPage(context, HomeMixesPage(services: s, radio: true))),
        _mixShelf(s, radios),
      ],
      if (other.isNotEmpty) ...[
        ShelfTitle('Твои миксы', onMore: () => openPage(context, HomeMixesPage(services: s, radio: false))),
        _mixShelf(s, other),
      ],
    ]);
  });
}

Widget _mixShelf(MobileServices s, List<HomeMix> mixes) => SizedBox(
  height: 190,
  child: ListView.separated(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
    itemCount: mixes.length, separatorBuilder: (_, __) => const SizedBox(width: 14),
    itemBuilder: (_, i) => _MixTile(services: s, mix: mixes[i])),
);

class _MixTile extends StatelessWidget {
  const _MixTile({required this.services, required this.mix});
  final MobileServices services;
  final HomeMix mix;

  @override
  Widget build(BuildContext context) => SizedBox(width: 140, child: InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: () => openPage(context, HomeMixPage(services: services, mix: mix)),
    onLongPress: () => playTracks(context, services, mix.tracks, 0),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      HomeMixArt(services: services, mix: mix, size: 140),
      const SizedBox(height: 8),
      Text(mix.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      Text(mix.tracks.map((t) => t.displayArtist).toSet().take(3).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13, color: C.muted)),
    ]),
  ));
}

class HomeMixArt extends StatelessWidget {
  const HomeMixArt({super.key, required this.services, required this.mix, required this.size});
  final MobileServices services;
  final HomeMix mix;
  final double size;

  @override
  Widget build(BuildContext context) {
    const colors = [Color(0xFFE2C67F), Color(0xFFA8BDE3), Color(0xFFDDA6B5), Color(0xFFB4C7A0), Color(0xFFC5AFE0)];
    final color = colors[mix.id.codeUnits.fold<int>(0, (a, b) => a + b) % colors.length];
    final covers = <Track>[];
    final seen = <String>{};
    for (final t in mix.tracks) {
      if (t.hasCover && seen.add(t.albumKey)) covers.add(t);
      if (covers.length == 3) break;
    }
    if (covers.isEmpty) covers.add(mix.tracks.first);
    return ClipRRect(borderRadius: BorderRadius.circular(12), child: SizedBox.square(dimension: size,
      child: Stack(fit: StackFit.expand, children: [
        ColoredBox(color: color),
        if (mix.radio)
          Center(child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < covers.length; i++) TrackCover(services: services, track: covers[i],
              size: size * (covers.length == 1 ? .58 : i == 1 ? .38 : .27), radius: size / 2),
          ]))
        else TrackCover(services: services, track: covers.first, size: size, radius: 0),
        Positioned(top: size * .06, left: size * .07, child: DecoratedBox(
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2), child: Text(
            mix.radio ? 'CAVEY RADIO' : 'CAVEY MIX', style: TextStyle(color: const Color(0xFF211D20), fontSize: size * .066, fontWeight: FontWeight.w800))),
        )),
        Positioned(left: 0, right: 0, bottom: size * .06, child: ColoredBox(color: color,
          child: Padding(padding: EdgeInsets.symmetric(horizontal: size * .06, vertical: size * .04),
            child: Text(mix.title, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: size * .105, height: 1.05, color: const Color(0xFF211D20), fontWeight: FontWeight.w800))))),
      ]),
    ));
  }
}

class HomeMixesPage extends StatelessWidget {
  const HomeMixesPage({super.key, required this.services, required this.radio});
  final MobileServices services;
  final bool radio;
  @override
  Widget build(BuildContext context) => SubPage(services: services, title: radio ? 'Рекомендации для тебя' : 'Твои миксы',
    child: AnimatedBuilder(animation: Listenable.merge([services.wave, services.library]), builder: (_, __) {
      final list = services.wave.homeMixes().where((m) => m.radio == radio).toList();
      return ListView.builder(itemCount: list.length, itemBuilder: (_, i) {
        final m = list[i];
        return ListTile(leading: HomeMixArt(services: services, mix: m, size: 52), title: Text(m.title),
          subtitle: Text(_songs(m.tracks.length)), trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => openPage(context, HomeMixPage(services: services, mix: m)));
      });
    }),
  );
}

class HomeMixPage extends StatelessWidget {
  const HomeMixPage({super.key, required this.services, required this.mix});
  final MobileServices services;
  final HomeMix mix;
  @override
  Widget build(BuildContext context) {
    final s = services;
    return Backdrop(services: s, track: mix.tracks.first, overlay: true, child: SubPage(
      services: s, title: mix.title,
      actions: [IconButton(tooltip: 'Сохранить в медиатеку', icon: const Icon(Icons.playlist_add_rounded), onPressed: s.library.me == null ? null : () {
        final id = s.library.createPlaylist(mix.title, mix.tracks.map((t) => t.id).toList());
        final p = s.library.playlist(id);
        if (p != null) openPlaylist(context, s, p);
      })],
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.all(20), child: Column(children: [
          HomeMixArt(services: s, mix: mix, size: math.min(220.0, MediaQuery.sizeOf(context).width - 48)),
          const SizedBox(height: 12),
          Text(mix.title, textAlign: TextAlign.center, style: display(26)),
          Text('${_songs(mix.tracks.length)} · персональная подборка', style: const TextStyle(color: C.muted)),
          const SizedBox(height: 16),
          KitPillButton(label: 'Слушать', icon: Icons.play_arrow_rounded, filled: true, onTap: () => playTracks(context, s, mix.tracks, 0)),
          const SizedBox(height: 8),
          DownloadButton(services: s, tracks: mix.tracks),
        ]))),
        SliverList.builder(itemCount: mix.tracks.length, itemBuilder: (_, i) => TrackTile(services: s, track: mix.tracks[i],
          onTap: () => playTracks(context, s, mix.tracks, i), onToast: (m) => toast(context, m))),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ]),
    ));
  }
}

void openArtistPage(BuildContext context, MobileServices services, Artist artist) {
  // Artist pages use a different header geometry from CollectionPage.
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LocalArtistPage(services: services, keyName: artist.key, fallback: artist)));
}

class LocalArtistPage extends StatefulWidget {
  const LocalArtistPage({super.key, required this.services, required this.keyName, required this.fallback});
  final MobileServices services;
  final String keyName;
  final Artist fallback;
  @override
  State<LocalArtistPage> createState() => _LocalArtistPageState();
}

class _LocalArtistPageState extends State<LocalArtistPage> {
  String? picture;
  @override
  void initState() {
    super.initState();
    unawaited(_photo());
  }

  Future<void> _photo() async {
    try {
      final r = await widget.services.web.search(widget.fallback.name);
      final match = r.artists.where((a) => a.name.trim().toLowerCase() == widget.fallback.name.trim().toLowerCase()).firstOrNull;
      if (mounted && match != null && match.picture.isNotEmpty) setState(() => picture = match.picture);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return AnimatedBuilder(animation: Listenable.merge([s.library, s.social]), builder: (_, __) {
      final a = s.library.artist(widget.keyName) ?? widget.fallback;
      final seen = <String>{};
      final albums = [for (final t in a.tracks) if (s.library.albumOf(t) case final album?) if (seen.add(album.key)) album]
        ..sort((a, b) => b.year.compareTo(a.year));
      final releases = albums.where((a) => a.tracks.length > 3).toList();
      final singles = albums.where((a) => a.tracks.length <= 3).toList();
      final plays = <String, int>{};
      for (final member in s.social.members.values) {
        for (final day in member.plays.values) {
          day.forEach((id, n) { final k = s.library.data.resolve(id); plays[k] = (plays[k] ?? 0) + n; });
        }
      }
      final popular = a.tracks.where((t) => (plays[t.id] ?? 0) > 0).toList()..sort((a, b) => (plays[b.id] ?? 0).compareTo(plays[a.id] ?? 0));
      final top = (popular.isEmpty ? a.tracks : popular).take(5).toList();
      return Backdrop(services: s, track: a.coverTrack, overlay: true, child: SubPage(
        services: s, title: a.name, actions: [
          IconButton(tooltip: 'Избранное', icon: Icon(s.library.isFavArtist(a.key) ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: s.library.isFavArtist(a.key) ? C.accent : C.text), onPressed: () => s.library.toggleFavArtist(a.key)),
        ],
        child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
          Center(child: picture == null ? TrackCover(services: s, track: a.coverTrack, size: 146, radius: 73)
            : NetImage(url: picture!, size: 146, radius: 73, icon: Icons.person_rounded)),
          const SizedBox(height: 12),
          Text(a.name, textAlign: TextAlign.center, style: display(28, weight: FontWeight.w700)),
          Text('${a.albums} альбомов · ${_songs(a.tracks.length)}', textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
          Padding(padding: const EdgeInsets.all(20), child: KitPillButton(label: 'Слушать', icon: Icons.play_arrow_rounded, filled: true,
            onTap: () => playTracks(context, s, a.tracks, 0))),
          ShelfTitle(popular.isEmpty ? 'Треки' : 'Популярные в библиотеке'),
          for (var i = 0; i < top.length; i++) TrackTile(services: s, track: top[i], onTap: () => playTracks(context, s, top, i), onToast: (m) => toast(context, m)),
          if (releases.isNotEmpty) ...[const ShelfTitle('Альбомы'), albumShelf(s, releases)],
          if (singles.isNotEmpty) ...[const ShelfTitle('Синглы и короткие релизы'), albumShelf(s, singles)],
          ShelfTitle('Все песни', onMore: () => openPage(context, SongsPage(services: s, title: a.name, trackIds: a.tracks.map((t) => t.id).toSet()))),
        ]),
      ));
    });
  }
}
