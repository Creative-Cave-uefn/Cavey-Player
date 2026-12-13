import 'dart:async';
import 'package:flutter/material.dart';

import '../app.dart';
import '../core/quiz_clip_player.dart';
import '../core/uploader_quiz.dart';
import '../core/visibility.dart';
import 'theme.dart';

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
      const Icon(Icons.headphones_rounded,size:34,color:C.accent),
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
    if(!_heard||_selected!=null||_complete)return;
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
    if(!_complete)unawaited(_listen());
  }

  void _restart() {
    setState((){
      _quiz=UploaderQuiz.fromTracks(widget.app.lib.allTracks);
      _index=_score=_answered=_skipped=0;
      _selected=null;_started=_complete=_replayed=_heard=false;_message=null;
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
          else if(_complete)...[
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
            Icon(playing?Icons.graphic_eq_rounded:Icons.headphones_rounded,size:52,color:C.accent),
            const SizedBox(height:12),
            Text(loading?'Подготавливаем отрывок…':playing?'Слушай отрывок':selected!=null?'Ответ принят':'Кто добавил эту песню?',
              style:display(19),textAlign:TextAlign.center),
            const SizedBox(height:10),
            if(!_started)const Text('8 секунд из песни. Основной плеер будет поставлен на паузу, очередь сохранится. Играть в активном джеме нельзя.',
              textAlign:TextAlign.center,style:TextStyle(color:C.muted)),
            if(_message!=null)Padding(padding:const EdgeInsets.only(top:8),child:Text(_message!,style:const TextStyle(color:C.muted))),
            if(widget.app.jam.active)const Text('Сначала выйди из джема.',style:TextStyle(color:C.danger)),
            const SizedBox(height:12),
            if(selected==null)...[
              if(playing)
                OutlinedButton(onPressed:()=>unawaited(_clip.stop(finished:true)),child:const Text('Остановить отрывок'))
              else if(!loading)
                OutlinedButton.icon(
                  onPressed:widget.app.jam.active||windowAway.value||(_heard&&_replayed)?null:()=>unawaited(_listen(replay:_heard)),
                  icon:const Icon(Icons.play_arrow_rounded),label:Text(_heard?'Повторить отрывок':_started?'Повторить попытку':'Начать')),
              const SizedBox(height:10),
            ],
            for(final option in round.options)
              Padding(padding:const EdgeInsets.only(bottom:7),child:OutlinedButton(
                onPressed:!_heard||selected!=null||loading?null:()=>_answer(option),
                child:Row(children:[
                  Expanded(child:Text(_name(option))),
                  if(selected!=null&&option==round.answer)const Icon(Icons.check_circle_outline,color:Colors.green),
                  if(selected==option&&option!=round.answer)const Icon(Icons.cancel_outlined,color:C.danger),
                ]),
              )),
            if(selected!=null)...[
              const SizedBox(height:12),
              Text(selected==round.answer?'Верно!':'Правильный ответ: ${_name(round.answer)}',style:display(18)),
              const SizedBox(height:6),
              Text('${round.track.displayArtist} — ${round.track.title}',style:const TextStyle(color:C.muted)),
              const SizedBox(height:12),
              FilledButton(onPressed:loading?null:()=>unawaited(_next()),child:Text(_index+1==_quiz.rounds.length?'Результат':'Следующий раунд')),
            ] else if(_started||_message!=null)
              TextButton(onPressed:loading?null:()=>unawaited(_next(skip:true)),child:const Text('Пропустить раунд')),
          ],
        ],
      ))),
      actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Закрыть'))],
    );
  }
}
