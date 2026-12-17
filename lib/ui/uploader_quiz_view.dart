import 'dart:async';
import 'dart:math' as math;
import 'widgets.dart';
import 'package:flutter/material.dart';

import '../app.dart';
import '../core/quiz_clip_player.dart';
import '../core/uploader_quiz.dart';
import '../core/visibility.dart';
import 'theme.dart';

enum _QuizMode { audio, cover, artist }
class UploaderQuizEntry extends StatelessWidget {
  const UploaderQuizEntry({super.key,required this.app});
  final AppServices app;
  @override
  Widget build(BuildContext context)=>Container(
    padding:const EdgeInsets.all(18),
    decoration:BoxDecoration(
      color:C.surface,borderRadius:BorderRadius.circular(14),
      border:Border.all(color:C.line),
    ),
    child:Row(children:[
      Icon(Icons.headphones_rounded,size:34,color:C.accent),
      const SizedBox(width:16),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('Кто загрузил?',style:display(20)),
        const SizedBox(height:4),
        const Text('Угадай человека по отрывку из общей медиатеки.',style:TextStyle(color:C.muted)),
      ])),
      const SizedBox(width:12),
      FilledButton.icon(icon:const Icon(Icons.play_arrow_rounded),label:const Text('Играть'),
        onPressed:() {
          final quiz=UploaderQuiz.fromTracks(app.lib.allTracks);
          showDialog<void>(context:context,builder:(_)=>_UploaderQuizDialog(app:app,quiz:quiz));
        }),
    ]),
  );
}

class _UploaderQuizDialog extends StatefulWidget {
  const _UploaderQuizDialog({required this.app,required this.quiz});
  final AppServices app;
  final UploaderQuiz quiz;
  @override
  State<_UploaderQuizDialog> createState()=>_UploaderQuizDialogState();
}

class _UploaderQuizDialogState extends State<_UploaderQuizDialog> {
  late UploaderQuiz _quiz=widget.quiz;
  late final QuizClipPlayer _clip=QuizClipPlayer(
    resolve:widget.app.player.resolveClipMedia,
    allowed:_allowed,volume:()=>widget.app.player.volume,
  );
  int _index=0,_score=0,_answered=0,_skipped=0;
  String? _selected;
  bool _started=false,_busy=false,_replayed=false,_heard=false;
  bool _complete=false;
  _QuizMode? _mode;
  bool get _audio => _mode == _QuizMode.audio;
  String? _message;
  UploaderRound get _round=>_quiz.rounds[_index];
  bool _allowed()=>!windowAway.value&&!widget.app.jam.active&&!widget.app.player.playing&&!widget.app.player.buffering&&widget.app.preview.current==null;
  String _name(String id) {
    final lib=widget.app.lib;
    for(final e in lib.people) {
      if(uploaderKey(e)==id)return lib.nameOf(e);
    }
    for(final e in widget.app.social.members.keys) {
      if(uploaderKey(e)==id)return lib.nameOf(e);
    }
    return lib.nameOf(id);
  }

  @override
  void initState() {
    super.initState();
    _clip.addListener(_clipChanged);
    widget.app.player.addListener(_audioChanged);
    widget.app.preview.addListener(_audioChanged);
    widget.app.jam.addListener(_audioChanged);
    windowAway.addListener(_audioChanged);
  }

  void _clipChanged() {
    if(!mounted)return;
    setState((){
      if(_clip.status==QuizClipStatus.playing)_heard=true;
      if(_clip.status==QuizClipStatus.failed)_message='Не удалось открыть отрывок. Повтори попытку или пропусти раунд.';
    });
  }

  void _audioChanged() {
    if(!mounted)return;
    if(!_allowed()&&(_clip.status==QuizClipStatus.loading||_clip.status==QuizClipStatus.playing)) {
      unawaited(_clip.stop());
      setState(()=>_message='Отрывок остановлен: окно скрыто, другой проигрыватель или джем активен.');
    } else {
      _clip.syncVolume();
    }
  }

  Future<void> _listen({bool replay=false}) async {
    if(_busy||_complete||_selected!=null||widget.app.jam.active||windowAway.value)return;
    setState((){_busy=true;_message=null;if(replay)_replayed=true;});
    try {
      // Only a deliberate quiz button pauses music. Never auto-resume after
      // the dialog: the user may have changed tracks or joined a session.
      await widget.app.preview.stop();
      if(!mounted||widget.app.jam.active||windowAway.value)return;
      if(widget.app.player.playing||widget.app.player.buffering)await widget.app.player.pause();
      if(!mounted)return;
      if(!_allowed()) {
        setState(()=>_message='Поставь основной плеер на паузу и повтори.');
        return;
      }
      setState(()=>_started=true);
      await _clip.play(_round.track,_round.startFraction);
    } catch (_) {
      if(mounted)setState(()=>_message='Не удалось начать отрывок.');
    } finally {
      if(mounted)setState(()=>_busy=false);
    }
  }

  void _answer(String option) {
    if(_mode == null || (_audio && !_heard)||_selected!=null||_complete)return;
    unawaited(_clip.stop());
    setState((){
      _selected=option;
      _answered++;
      if(option==_round.answer)_score++;
    });
  }

  Future<void> _next({bool skip=false}) async {
    if(_busy||_complete)return;
    setState(()=>_busy=true);
    await _clip.stop();
    if(!mounted)return;
    setState((){
      if(skip)_skipped++;
      if(_index+1>=_quiz.rounds.length){_complete=true;}
      else {_index++;_selected=null;_replayed=false;_heard=false;}
      _message=null;_busy=false;
    });
    if(!_complete && _audio)unawaited(_listen());
  }

  void _restart() {
    setState((){
      _quiz=UploaderQuiz.fromTracks(widget.app.lib.allTracks);
      _index=_score=_answered=_skipped=0;
      _selected=null;_started=_complete=_replayed=_heard=false;_message=null;_mode=null;
    });
  }

  @override
  void dispose() {
    widget.app.player.removeListener(_audioChanged);
    widget.app.preview.removeListener(_audioChanged);
    widget.app.jam.removeListener(_audioChanged);
    windowAway.removeListener(_audioChanged);
    _clip.removeListener(_clipChanged);
    _clip.dispose();
    super.dispose();
  }

  Widget _choice(String option, UploaderRound round, bool loading) {
    final selected = _selected;
    final correct = selected != null && option == round.answer;
    final wrong = selected == option && option != round.answer;
    final color = correct ? Colors.greenAccent : wrong ? C.danger : C.line;
    return AnimatedScale(
      scale: correct ? 1.04 : wrong ? .96 : 1,
      duration: const Duration(milliseconds: 220),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        decoration: BoxDecoration(color: correct || wrong ? color.withValues(alpha:.13) : C.surface,
          border: Border.all(color:color),borderRadius:BorderRadius.circular(14)),
        child: Material(type:MaterialType.transparency,child:InkWell(
          borderRadius:BorderRadius.circular(14),
          onTap: selected != null || loading || (_audio && !_heard) ? null : ()=>_answer(option),
          child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
            Avatar(email:option,name:_name(option),size:44),
            const SizedBox(height:8),
            Text(_name(option),maxLines:1,overflow:TextOverflow.ellipsis),
            if(correct || wrong) Icon(correct?Icons.check_circle_outline:Icons.cancel_outlined,color:color,size:18),
          ]),
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final round=_quiz.rounds.isEmpty?null:_round;
    final playing=_clip.status==QuizClipStatus.playing;
    final loading=_clip.status==QuizClipStatus.loading||_busy;
    final selected=_selected;
    return AlertDialog(
      title:Text(_complete?'Результат':'Кто загрузил?'),
      content:SizedBox(width:460,child:SingleChildScrollView(child:Column(
        mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          if(round==null)
            const Text('Для игры нужны песни как минимум двух участников с известным автором загрузки.')
          else if(_mode == null)...[
            Text('Выбери формат игры',style:display(20)),
            const SizedBox(height:12),
            Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
            for(final (mode,label,icon) in [
              (_QuizMode.audio,'Угадай по отрывку',Icons.headphones_rounded),
              (_QuizMode.cover,'Угадай по обложке',Icons.album_outlined),
              (_QuizMode.artist,'Угадай по исполнителю',Icons.person_outline_rounded),
            ]) Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:5),child:Column(children:[
              AspectRatio(aspectRatio:1,child:OutlinedButton(
              style:OutlinedButton.styleFrom(shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(14))),
              onPressed:()=>setState((){
                if(mode == _QuizMode.cover) {
                  final quiz = UploaderQuiz.fromTracks(widget.app.lib.allTracks.where((t)=>t.hasCover));
                  if(quiz.rounds.isEmpty) {_message='Недостаточно треков с обложками у разных участников.';return;}
                  _quiz=quiz;
                } else {_quiz=UploaderQuiz.fromTracks(widget.app.lib.allTracks);}
                _mode=mode;_message=null;
              }),child:Icon(icon,size:40))),
              const SizedBox(height:10),
              Text(label,textAlign:TextAlign.center,maxLines:2),
            ]))),
            ]),
            if(_message!=null)Text(_message!,style:const TextStyle(color:C.muted)),
          ] else if(_complete)...[
            Text('$_score из ${_quiz.rounds.length}',style:display(36),textAlign:TextAlign.center),
            const SizedBox(height:12),
            Text('Ответов: $_answered · пропущено: $_skipped',textAlign:TextAlign.center,style:const TextStyle(color:C.muted)),
            const SizedBox(height:16),
            FilledButton(onPressed:_restart,child:const Text('Сыграть ещё')),
          ] else ...[
            Row(children:[
              Expanded(child:Text('Раунд ${_index+1} / ${_quiz.rounds.length}',style:const TextStyle(color:C.muted))),
              Text('$_score верно',style:const TextStyle(color:C.muted)),
            ]),
            const SizedBox(height:8),
            LinearProgressIndicator(value:(_index+1)/_quiz.rounds.length),
            const SizedBox(height:20),
            AnimatedSwitcher(duration:const Duration(milliseconds:250),
              child: _mode == _QuizMode.cover
                ? CoverImage(key:ValueKey(round.track.id),track:round.track,size:140,radius:12)
                : _mode == _QuizMode.artist
                  ? Text(round.track.displayArtist,key:ValueKey(round.track.id),style:display(26),textAlign:TextAlign.center)
                  : _QuizBars(key:ValueKey(playing),playing:playing)),

            const SizedBox(height:12),
            Text(loading?'Подготавливаем отрывок…':playing?'Слушай отрывок':selected!=null?'Ответ принят':'Кто добавил эту песню?',
              style:display(19),textAlign:TextAlign.center),
            const SizedBox(height:10),
            if(_audio && !_started)const Text('8 секунд из песни. Основной плеер будет поставлен на паузу, очередь сохранится. Играть в активном джеме нельзя.',
              textAlign:TextAlign.center,style:TextStyle(color:C.muted)),
            if(_message!=null)Padding(padding:const EdgeInsets.only(top:8),child:Text(_message!,style:const TextStyle(color:C.muted))),
            if(widget.app.jam.active)const Text('Сначала выйди из джема.',style:TextStyle(color:C.danger)),
            const SizedBox(height:12),
            if(_audio && selected==null)...[
              if(playing)
                OutlinedButton(onPressed:()=>unawaited(_clip.stop(finished:true)),child:const Text('Остановить отрывок'))
              else if(!loading)
                OutlinedButton.icon(
                  onPressed:widget.app.jam.active||windowAway.value||(_heard&&_replayed)?null:()=>unawaited(_listen(replay:_heard)),
                  icon:const Icon(Icons.play_arrow_rounded),label:Text(_heard?'Повторить отрывок':_started?'Повторить попытку':'Начать')),
              const SizedBox(height:10),
            ],
            AnimatedSwitcher(duration:const Duration(milliseconds:260),child:GridView.count(
              key:ValueKey(_index),crossAxisCount:round.options.length == 2 ? 2 : 4,
              crossAxisSpacing:8,mainAxisSpacing:8,shrinkWrap:true,
              physics:const NeverScrollableScrollPhysics(),
              children:[for(final option in round.options)_choice(option,round,loading)],
            )),
            if(selected!=null)...[
              const SizedBox(height:12),
              TweenAnimationBuilder<double>(tween:Tween(begin:0,end:1),duration:const Duration(milliseconds:300),
                builder:(_,v,child)=>Opacity(opacity:v,child:Transform.translate(offset:Offset(0,8*(1-v)),child:child)),
                child:Text(selected==round.answer?'Верно!':'Правильный ответ: ${_name(round.answer)}',style:display(18))),
              const SizedBox(height:6),
              Text('${round.track.displayArtist} — ${round.track.title}',style:const TextStyle(color:C.muted)),
              const SizedBox(height:12),
              FilledButton(onPressed:loading?null:()=>unawaited(_next()),child:Text(_index+1==_quiz.rounds.length?'Результат':'Следующий раунд')),
            ] else if(!_audio||_started||_message!=null)
              TextButton(onPressed:loading?null:()=>unawaited(_next(skip:true)),child:const Text('Пропустить раунд')),
          ],
        ],
      ))),
      actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Закрыть'))],
    );
  }
}

class _QuizBars extends StatefulWidget {
  final bool playing;
  const _QuizBars({super.key,required this.playing});
  @override State<_QuizBars> createState()=>_QuizBarsState();
}
class _QuizBarsState extends State<_QuizBars> with SingleTickerProviderStateMixin {
  late final AnimationController _anim=AnimationController(vsync:this,duration:const Duration(milliseconds:900));
  @override void initState(){super.initState();if(widget.playing)_anim.repeat();}
  @override void dispose(){_anim.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>SizedBox(height:52,child:AnimatedBuilder(animation:_anim,builder:(_,__)=>Row(
    mainAxisAlignment:MainAxisAlignment.center,children:[
      for(var i=0;i<7;i++) Container(width:5,height:widget.playing?12+36*(.5+.5*math.sin(_anim.value*2*math.pi+i*1.1)):12,
        margin:const EdgeInsets.symmetric(horizontal:3),decoration:BoxDecoration(color:C.accent,borderRadius:BorderRadius.circular(4))),
    ],
  )));
}
