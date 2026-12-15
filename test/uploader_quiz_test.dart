import 'dart:math';
import 'package:cave_player/core/models.dart';
import 'package:cave_player/core/uploader_quiz.dart';
import 'package:flutter_test/flutter_test.dart';

Track track(String id,String by,{int? ms})=>Track(id:id,source:'folder',title:id,artist:'artist',album:'album',
  albumArtist:'artist',no:null,year:'',pic:null,cover:null,modified:'',size:10,by:by,path:'')..durationMs=ms;
void main(){
  test('uses real uploader, balances choices, excludes unknown and short tracks',(){
    final tracks=[for(var i=0;i<20;i++)track('a$i','Alice'),
      track('b1',' BOB '),track('b2','bob'),track('c1','Carol'),
      track('unknown',''),track('short','Bob',ms:2000),track('b1','Bob')];
    final quiz=UploaderQuiz.fromTracks(tracks,random:Random(42));
    expect(quiz.rounds.length,10);
    expect(quiz.rounds.map((r)=>r.track.id).toSet().length,10);
    expect(quiz.rounds.take(3).map((r)=>r.answer).toSet(),{'alice','bob','carol'});
    for(final r in quiz.rounds){
      expect(r.options.toSet().length,3);
      expect(r.options,contains(r.answer));
      expect(r.track.id,isNot(anyOf('unknown','short')));
      expect(r.startFraction,inInclusiveRange(.15,.80));
    }
  });
  test('requires two distinct known uploaders',(){
    expect(UploaderQuiz.fromTracks([track('1','Alice'),track('2','alice')]).rounds,isEmpty);
  });
}
