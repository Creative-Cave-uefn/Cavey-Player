import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../core/lyrics.dart';
import 'adaptive_lyrics.dart';
import 'live_lyrics_options.dart';

/// Shape the paragraph once. Timing rectangles control color, never cut or
/// independently transform glyphs. This preserves kerning and ligatures.
class KaraokeLayout {
  final TextPainter text;
  final TextPainter? glow;
  final List<List<ui.TextBox>> boxes;
  final List<(Rect, int, int)> motionBoxes;
  final Map<int,List<AdaptiveGlyph>> adaptive;
  final double width,height,fontSize,edgeWidth;
  final Rect inkBounds;
  final Duration finishAt;
  final bool right;
  ui.Picture? finished;
  KaraokeLayout._(this.text,this.glow,this.boxes,this.motionBoxes,this.adaptive,this.width,
    this.height,this.fontSize,this.edgeWidth,this.inkBounds,this.finishAt,this.right);

  factory KaraokeLayout.build(String value,List<KWord> words,TextStyle style,
      double width,TextDirection direction,TextScaler scaler,bool right,
      LiveLyricsOptions? options,bool background) {
    TextPainter make(TextStyle st)=>TextPainter(
      text:TextSpan(text:value,style:st),textDirection:direction,textScaler:scaler,
      textAlign:right?TextAlign.right:TextAlign.left,
    )..layout(minWidth:width,maxWidth:width);
    final tuning=options?.has('adaptive')==true?options!.tuning:null;
    final fontSize=scaler.scale(style.fontSize??20);
    final text=make(style.copyWith(color:Colors.white));
    final glow=options?.has('glow')==true?make(style.copyWith(
      foreground:Paint()
        ..color=Colors.white.withValues(alpha:tuning == null ? 0.35 :
          (tuning.get('glow')/100).clamp(0.0,1.0).toDouble())
        ..maskFilter=MaskFilter.blur(BlurStyle.normal,math.max(1.0,fontSize*.13)),
    )):null;
    final boxes=<List<ui.TextBox>>[];
    var end=Duration.zero;
    for(final w in words){
      if(w.end>end)end=w.end;
      if(w.start>end)end=w.start;
      final from=w.from.clamp(0,value.length),to=w.to.clamp(0,value.length);
      boxes.add(to>from?text.getBoxesForSelection(TextSelection(baseOffset:from,extentOffset:to)):const <ui.TextBox>[]);
    }
    final plan=tuning==null?<int,List<AdaptiveGlyph>>{}:
        planAdaptiveGlyphs(value,words,tuning,background:background);
    Rect? ink;
    for(final b in text.getBoxesForSelection(TextSelection(baseOffset:0,extentOffset:value.length))){
      final r=b.toRect();
      ink=ink==null?r:ink.expandToInclude(r);
    }
    final settle=plan.isEmpty||tuning==null?Duration.zero:Duration(milliseconds:tuning.release.round());
    final motionBoxes = <(Rect, int, int)>[];
    // Whole lexical words for scale/lift, grapheme positions for wave.
    final wave = options?.has('rhythm') == true;
    final units = wave ? RegExp(r'[^\s]', unicode: true) : RegExp(r'\S+');
    for (final m in units.allMatches(value)) {
      final indices = [for (var i = 0; i < words.length; i++) if (words[i].from < m.end && words[i].to > m.start) i];
      if (indices.isEmpty) continue;
      for (final b in text.getBoxesForSelection(TextSelection(baseOffset: m.start, extentOffset: m.end))) {
        if (b.right > b.left) motionBoxes.add((b.toRect(), indices.first, indices.last));
      }
    }
    return KaraokeLayout._(text,glow,boxes,motionBoxes,plan,width,text.height,fontSize,
      fontSize*(tuning == null ? 0.45 :tuning.get('edge')/100),
      ink??Rect.fromLTWH(0,0,width,text.height),end+settle,right);
  }

  void dispose(){
    text.dispose();
    glow?.dispose();
    finished?.dispose();
    finished=null;
  }
}

/// One coherent transform and one alpha mask. No per-letter clips, no
/// independently shifted fragments, no rectangular blur cutoffs.
class KaraokePainter extends CustomPainter {
  final KaraokeLayout layout;
  final List<KWord> words;
  final Duration Function() now;
  final LiveLyricsOptions? options;
  final double Function() waveEnergy;
  final VoidCallback onDone;
  KaraokePainter(this.layout,this.words,this.now,Listenable repaint,this.options,
    this.waveEnergy,this.onDone):super(repaint:repaint);
  bool has(String key)=>options?.has(key)??false;
  double get strength=>options?.intensity??0;
  bool get soft=>has('fluid');
  double progress(KWord w,Duration t){
    if(!soft)return t>=w.start?1.0:0.0;
    final us=(w.end-w.start).inMicroseconds;
    return us<=0?(t>=w.start?1.0:0.0):
      ((t-w.start).inMicroseconds/us).clamp(0.0,1.0).toDouble();
  }

  @override
  void paint(Canvas canvas,Size size){
    if(size.isEmpty)return;
    final t=now();
    if(words.isNotEmpty&&t>=layout.finishAt){
      canvas.drawPicture(layout.finished??=_record());
      WidgetsBinding.instance.addPostFrameCallback((_)=>onDone());
      return;
    }
    final moving = has('scale') || has('emphasis') || has('rhythm');
    if (!moving || layout.motionBoxes.isEmpty) {
      _paintText(canvas,t,0);
      return;
    }
    // Record the shaped and colored paragraph once, without the glow.
    // Transform only the selected glyph/word region, leaving others still.
    final recorder = ui.PictureRecorder();
    _paintText(Canvas(recorder), t, 0, allowGlow: false);
    final picture = recorder.endRecording();
    if (has('glow')) _paintGlow(canvas, t, 0);
    final excluded = Path();
    final parts = <(Rect, double, double)>[];
    for (var k = 0; k < layout.motionBoxes.length; k++) {
      final (r, first, last) = layout.motionBoxes[k];
      final start = words[first].start, end = words[last].end;
      final ms = (end - start).inMicroseconds / 1000;
      final gate = LyricsMotion.wordGate((t-start).inMicroseconds/1000, ms);
      var accent = ms >= 650 ? gate : 0.0;
      if (has('adaptive')) {
        final tuning = options!.tuning;
        for (var i = first; i <= last; i++) {
          for (final glyph in layout.adaptive[i] ?? const <AdaptiveGlyph>[]) {
            accent = math.max(accent, glyph.envelopeAt(t, tuning) * tuning.strength(glyph.groupMs));
          }
        }
      }
      final scaleAmount = has('adaptive') ? options!.tuning.get('scale') / 100 : .08;
      final liftAmount = has('adaptive') ? options!.tuning.get('lift') / 100 : .10;
      final scale = has('scale') ? 1 + scaleAmount * (has('adaptive') ? accent : gate) * strength : 1.0;
      final lift = has('emphasis') ? -layout.fontSize * liftAmount * accent * strength : 0.0;
      final wave = has('rhythm') ? math.sin(t.inMicroseconds/1000000*2*math.pi*1.2-k*.65) *
          (options?.waveAmplitude??2)*strength*waveEnergy().clamp(0.0,1.0)*gate : 0.0;
      if ((scale-1).abs() < .001 && (lift+wave).abs() < .01) continue;
      final rect = Rect.fromLTRB(r.left, r.top-2, r.right, r.bottom+2);
      excluded.addRect(rect);
      parts.add((rect, scale, lift+wave));
    }
    canvas.save();
    canvas.clipPath(Path.combine(PathOperation.difference,
      Path()..addRect(layout.inkBounds.inflate(layout.fontSize)), excluded));
    canvas.drawPicture(picture);
    canvas.restore();
    for (final (r, scale, dy) in parts) {
      canvas.save();
      canvas.translate(r.center.dx, r.center.dy + dy);
      canvas.scale(scale);
      canvas.translate(-r.center.dx,-r.center.dy);
      canvas.clipRect(r, doAntiAlias:false);
      canvas.drawPicture(picture);
      canvas.restore();
    }
    picture.dispose();
  }

  /// Render the color sweep, then mask the entire color layer once with the
  /// original shaped paragraph. No glyph can be drawn twice at a boundary.
  void _paintText(Canvas canvas,Duration t,double motion,{bool allowGlow=true}){
    final l=layout;
    if (allowGlow) _paintGlow(canvas, t, motion);
    // Without fluid fill, the active lyric is lit as a complete line.
    // Native word/syllable timings still drive glow and motion independently.
    if (!soft) {
      l.text.paint(canvas, Offset.zero);
      return;
    }
    final bounds=l.inkBounds.expandToInclude(Rect.fromLTWH(0,0,l.width,l.height)).inflate(2);
    canvas.saveLayer(bounds,Paint());
    canvas.drawRect(bounds,Paint()..color=const Color(0x59FFFFFF));
    final solid=Paint()..color=Colors.white;
    final fade=soft?l.edgeWidth:0.0;
    for(var k=0;k<words.length;k++){
      final f=progress(words[k],t);
      if(f<=0)continue;
      final boxes=l.boxes[k];
      final totalWidth=boxes.fold<double>(0,(n,b)=>n+b.right-b.left);
      final front=LyricsMotion.gradientEnd(totalWidth,fade,f);
      var passed=0.0;
      for(final b in boxes){
        final width=b.right-b.left;
        if(width<=0)continue;
        final rtl=b.direction==TextDirection.rtl;
        final r=b.toRect();
        final area=Rect.fromLTRB(r.left,r.top-2,r.right,r.bottom+2);
        final local=front-passed;
        passed+=width;
        if(local<=0)continue;
        if(f>=1||local-fade>=width){
          canvas.drawRect(area,solid);
        }else if(fade<=0){
          final w=local.clamp(0.0,width).toDouble();
          canvas.drawRect(Rect.fromLTRB(rtl?r.right-w:r.left,area.top,
            rtl?r.right:r.left+w,area.bottom),solid);
        }else{
          final x=rtl?r.right-local:r.left+local;
          final shader=ui.Gradient.linear(Offset(x+(rtl?fade:-fade),0),Offset(x,0),
            const [Colors.white,Color(0xD7FFFFFF),Color(0x80FFFFFF),Color(0x28FFFFFF),Color(0x00FFFFFF)],
            const [0,.25,.5,.75,1]);
          canvas.drawRect(area,Paint()..shader=shader);
        }
      }
    }
    // Apply dstIn to the complete layer, not to individual glyph draws.
    canvas.saveLayer(bounds,Paint()..blendMode=BlendMode.dstIn);
    l.text.paint(canvas,Offset.zero);
    canvas.restore();
    canvas.restore();
  }

  void _paintGlow(Canvas canvas, Duration t, double motion) {
    final l = layout;
    var total=0.0,sung=0.0;
    for(var k=0;k<words.length;k++){
      final width=l.boxes[k].fold<double>(0,(n,b)=>n+b.right-b.left);
      total+=width;
      sung+=width*progress(words[k],t);
    }
    final fraction=total>0?(sung/total).clamp(0.0,1.0).toDouble():0.0;
    final glow=l.glow;
    if(glow!=null&&fraction>0){
      final amount=(.22*LyricsMotion.smoothstep(fraction)+.30*motion)*strength;
      if(amount>.001){
        canvas.saveLayer(l.inkBounds.inflate(l.fontSize*.7),
          Paint()..color=Colors.white.withValues(alpha:amount.clamp(0.0,1.0).toDouble()));
        glow.paint(canvas,Offset.zero);
        canvas.restore();
      }
    }
  }

  ui.Picture _record(){
    final recorder=ui.PictureRecorder();
    _paintText(Canvas(recorder),layout.finishAt,0);
    return recorder.endRecording();
  }
  @override
  bool shouldRepaint(KaraokePainter old)=>!identical(old.layout,layout)||
    old.words!=words||old.options?.signature!=options?.signature;
}
