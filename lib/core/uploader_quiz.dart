import 'dart:math' as math;

import 'models.dart';

String uploaderKey(String raw) => raw.trim().toLowerCase();

class UploaderRound {
  final Track track;
  final List<String> options;
  final double startFraction;
  const UploaderRound(this.track,this.options,this.startFraction);
  String get answer => uploaderKey(track.by);
}

/// Uses only the explicit uploader, never the source-folder owner or artist.
/// Duplicate track IDs and unknown attribution are excluded. Pick uploaders
/// in shuffled cycles so a prolific uploader does not dominate the game.
class UploaderQuiz {
  final List<UploaderRound> rounds;
  const UploaderQuiz(this.rounds);

  factory UploaderQuiz.fromTracks(Iterable<Track> tracks, {math.Random? random, int maxRounds=10}) {
    final rng=random??math.Random();
    final groups=<String,List<Track>>{};
    final seen=<String>{};
    for(final t in tracks) {
      final owner=uploaderKey(t.by);
      if(owner.isEmpty || t.id.isEmpty || (t.durationMs!=null && t.durationMs!<8000) || !seen.add(t.id)) continue;
      groups.putIfAbsent(owner,()=>[]).add(t);
    }
    final owners=groups.keys.toList();
    if(owners.length<2 || maxRounds<=0) return const UploaderQuiz([]);
    for(final list in groups.values) { list.shuffle(rng); }
    final rounds=<UploaderRound>[];
    while(rounds.length<maxRounds) {
      final order=owners.where((o)=>groups[o]!.isNotEmpty).toList()..shuffle(rng);
      if(order.isEmpty) break;
      for(final owner in order) {
        if(rounds.length>=maxRounds) break;
        final track=groups[owner]!.removeLast();
        final distractors=owners.where((o)=>o!=owner).toList()..shuffle(rng);
        final options=[owner,...distractors.take(3)]..shuffle(rng);
        rounds.add(UploaderRound(track,List.unmodifiable(options),.15+rng.nextDouble()*.65));
      }
    }
    return UploaderQuiz(List.unmodifiable(rounds));
  }
}
