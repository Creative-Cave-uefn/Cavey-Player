// Уведомления «Вам»: кто-то добавил загруженный вами трек в любимое или плейлист, или поделился с вами треком.
// Источник — события в личных файлах друзей (cave-data/user-<почта>.json), поэтому здесь только разбор таких событий.

enum NoticeKind { like, addToPlaylist, share, jamInvite, jamRequest }

/// Сколько действует приглашение в джем и запрос на вход
const jamInviteTtl = Duration(minutes: 10);

class Notice {
  final NoticeKind kind;
  final String from; // почта того, кто это сделал
  final DateTime at;
  final List<String> trackIds;

  /// Название плейлиста; только если плейлист открытый, иначе null
  final String? playlist;

  /// Подпись к «поделился»
  final String? note;

  /// Идентификатор джем-сессии (для приглашений и запросов)
  final String? jam;

  /// Приглашение — ответ на мой запрос: войти сразу, без подтверждения
  final bool reply;

  /// Организатор джема (почта), если приглашавший знает его
  final String? host;

  /// Если поделились не треком, а альбомом, исполнителем или плейлистом: что именно (album, artist, playlist), ключ и название
  final String? thing;
  final String? thingKey;
  final String? thingTitle;
  const Notice(this.kind, this.from, this.at, this.trackIds,
      {this.playlist, this.note, this.jam, this.reply = false, this.host, this.thing, this.thingKey, this.thingTitle});

  bool get isJam => kind == NoticeKind.jamInvite || kind == NoticeKind.jamRequest;

  /// Приглашение или запрос уже не действуют
  bool expired(DateTime now) => isJam && now.difference(at) > jamInviteTtl;

  /// Устойчивый ключ: одно и то же событие после каждого опроса получает тот же
  String get id => '${kind.name}|$from|${at.toUtc().toIso8601String()}';
}

/// Сколько треков кладём в одно событие «добавил в плейлист» (чтобы не раздувать файл статуса)
const maxAddedTracksInEvent = 40;

/// Выбирает из событий друзей те, что касаются [me]. Свои события пропускаются.
/// [uploaderOf] — кто загрузил трек (почта; пусто, если неизвестно). Новые сверху.
List<Notice> collectNotices({
  required String me,
  required Iterable<(String email, DateTime at, Map<String, dynamic> data)> events,
  required String Function(String trackId) uploaderOf,
}) {
  if (me.isEmpty) return const [];
  final out = <Notice>[];
  for (final (email, at, d) in events) {
    if (email == me) continue;
    switch ('${d['k']}') {
      case 'like':
        final id = '${d['track']}';
        if (uploaderOf(id) == me) out.add(Notice(NoticeKind.like, email, at, [id]));
      case 'addpl':
        final mine = [
          for (final x in (d['tracks'] as List? ?? const []))
            if (uploaderOf('$x') == me) '$x'
        ];
        if (mine.isNotEmpty) {
          final name = d['name'];
          out.add(Notice(NoticeKind.addToPlaylist, email, at, mine, playlist: name is String && name.isNotEmpty ? name : null));
        }
      case 'share':
        final to = [for (final x in (d['to'] as List? ?? const [])) '$x'];
        final note = '${d['note'] ?? ''}'.trim();
        if (to.contains(me) && d['track'] != null) {
          out.add(Notice(NoticeKind.share, email, at, ['${d['track']}'], note: note.isEmpty ? null : note));
        } else if (to.contains(me) && const {'album', 'artist', 'playlist'}.contains('${d['kind']}') && '${d['key'] ?? ''}'.isNotEmpty) {
          out.add(Notice(NoticeKind.share, email, at, const [],
              note: note.isEmpty ? null : note, thing: '${d['kind']}', thingKey: '${d['key']}', thingTitle: '${d['title'] ?? ''}'));
        }
      case 'jaminv':
        // Приглашение в джем: только свежее и только мне
        final to = [for (final x in (d['to'] as List? ?? const [])) '$x'];
        if (to.contains(me) && d['jam'] != null) {
          final h = '${d['host'] ?? ''}';
          out.add(Notice(NoticeKind.jamInvite, email, at, const [],
              jam: '${d['jam']}', reply: d['re'] == true, host: h.isEmpty ? null : h));
        }
      case 'jamreq':
        // Запрос «попроситься в джем» приходит всем участникам
        final to = [for (final x in (d['to'] as List? ?? const [])) '$x'];
        if (to.contains(me) && d['jam'] != null) {
          out.add(Notice(NoticeKind.jamRequest, email, at, const [], jam: '${d['jam']}'));
        }
    }
  }
  out.sort((a, b) => b.at.compareTo(a.at));
  return out;
}

/// Только то, что новее отметки [seen] (ISO-время последнего уже показанного). Без отметки — ничего:
/// при первом запуске старые события уведомлениями не сыплются.
List<Notice> freshNotices(List<Notice> all, String? seen) {
  final since = seen == null ? null : DateTime.tryParse(seen);
  if (since == null) return const [];
  return [for (final n in all) if (n.at.isAfter(since)) n];
}

/// Текст уведомления. [label] — «Название — Исполнитель» для трека, [title] — только название
String noticeText(Notice n, {required String who, required String Function(String id) title, required String Function(String id) label}) {
  final first = n.trackIds.isEmpty ? '' : n.trackIds.first;
  switch (n.kind) {
    case NoticeKind.jamInvite:
      return '$who зовёт в джем';
    case NoticeKind.jamRequest:
      return '$who просится в джем';
    case NoticeKind.like:
      return '$who: «${title(first)}» в любимом';
    case NoticeKind.addToPlaylist:
      final where = n.playlist == null ? 'в плейлисте' : 'в плейлисте «${n.playlist}»';
      return n.trackIds.length == 1
          ? '$who: «${title(first)}» $where'
          : '$who: ваши треки (${n.trackIds.length}) $where';
    case NoticeKind.share:
      if (n.thing != null) return '$who делится ${thingPhrase(n)}';
      return '$who делится: ${label(first)}';
  }
}

/// «альбомом «Название»» / «исполнителем «Имя»» / «плейлистом «Название»»
String thingPhrase(Notice n) {
  final what = switch (n.thing) { 'album' => 'альбомом', 'artist' => 'исполнителем', 'tag' => 'тегом', _ => 'плейлистом' };
  final t = (n.thingTitle ?? '').trim();
  return t.isEmpty ? what : '$what «$t»';
}

/// Текст уведомления без имени (имя стоит в заголовке карточки): «Трек» в любимом, «Делится альбомом…»
String noticeBodyText(Notice n, {required String Function(String id) title, required String Function(String id) label}) {
  var t = noticeText(n, who: '', title: title, label: label).trim();
  if (t.startsWith(':')) t = t.substring(1).trim();
  return t.isEmpty ? t : '${t[0].toUpperCase()}${t.substring(1)}';
}
