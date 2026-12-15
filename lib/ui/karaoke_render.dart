import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../core/lyrics.dart';
import 'adaptive_lyrics.dart';
import 'live_lyrics_options.dart';

/// Shape the paragraph once; cache timing and grapheme selection geometry.
/// Local effects reuse the original shaped paragraph rather than reflow text.
class KaraokeLayout {
  final TextPainter text;
  final TextPainter? glow;
  final List<List<ui.TextBox>> boxes;
  final Map<int,List<AdaptiveGlyph>> adaptive;
  final Map<AdaptiveGlyph,List<ui.TextBox>> glyphBoxes;
  final double width,height,fontSize,edgeWidth;
  final Rect inkBounds;
  final Duration finishAt;
  final bool right;
  ui.Picture? finished;
  KaraokeLayout._(this.text,this.glow,this.boxes,this.adaptive,this.glyphBoxes,this.width,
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
    final glyphBoxes = <AdaptiveGlyph,List<ui.TextBox>>{};
    for (final glyph in plan.values.expand((g) => g)) {
      glyphBoxes[glyph] = text.getBoxesForSelection(TextSelection(baseOffset:glyph.from,extentOffset:glyph.to));
    }
    Rect? ink;
    for(final b in text.getBoxesForSelection(TextSelection(baseOffset:0,extentOffset:value.length))){
      final r=b.toRect();
      ink=ink==null?r:ink.expandToInclude(r);
    }
    final settle=plan.isEmpty||tuning==null?Duration.zero:Duration(milliseconds:tuning.release.round());
    return KaraokeLayout._(text,glow,boxes,plan,glyphBoxes,width,text.height,fontSize,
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

/// The base paragraph never scales for a word effect. Only timed regions
/// are moved, with their original positions and shaping preserved.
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
  bool get soft=>has('fluid')||options?.enabled!=true;
  double progress(KWord w,Duration t){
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
    final regions = <(Rect, double, double, double)>[];
    final adaptive = has('adaptive');
    final tuning = options?.tuning;
    final wave = has('rhythm') ?
      math.sin(t.inMicroseconds/1000000*2*math.pi*1.2)*
      (options?.waveAmplitude??2)*strength*waveEnergy().clamp(0.0,1.0) : 0.0;
    void add(List<ui.TextBox> boxes, double envelope, double rhythm) {
      final motion = envelope * strength;
      final requested = adaptive ? tuning!.get('scale') / 100 : .08;
      final scale = has('scale') ? 1 + requested * motion : 1.0;
      final liftFactor = adaptive ? tuning!.get('lift') / 100 : .06;
      final lift = (has('emphasis') ? -layout.fontSize * liftFactor * motion : 0.0) + wave * rhythm;
      final glow = has('glow') ? motion : 0.0;
      if ((scale-1).abs()<.001 && lift.abs()<.05 && glow<.001) return;
      for (final b in boxes) {
        final r = b.toRect();
        if (!r.isEmpty) regions.add((r,scale,lift,glow));
      }
    }
    for (var k=0;k<words.length;k++) {
      final w=words[k], ms=(w.end-w.start).inMicroseconds/1000;
      final gate=LyricsMotion.wordGate((t-w.start).inMicroseconds/1000,ms);
      final glyphs=layout.adaptive[k];
      if (adaptive && glyphs!=null && glyphs.isNotEmpty) {
        for (final glyph in glyphs) {
          add(layout.glyphBoxes[glyph]??const <ui.TextBox>[],
            glyph.envelopeAt(t,tuning!)*tuning.strength(glyph.groupMs),gate);
        }
      } else {
        add(layout.boxes[k],ms>=650?gate:0.0,gate);
      }
    }
    if (regions.isEmpty) {
      _paintText(canvas,t,0);
      return;
    }
    // Record the shaped color sweep once. Draw the rest in place, then
    // transform only the active regions; never transform the whole line.
    final rec=ui.PictureRecorder();
    _paintText(Canvas(rec),t,0);
    final picture=rec.endRecording();
    try {
      canvas.save();
      for (final region in regions) {
        canvas.clipRect(region.$1,clipOp:ClipOp.difference,doAntiAlias:false);
      }
      canvas.drawPicture(picture);
      canvas.restore();
      for (final (rect,scale,lift,glow) in regions) {
        final anchor=rect.center;
        canvas.save();
        canvas.translate(anchor.dx,anchor.dy+lift);
        canvas.scale(scale);
        canvas.translate(-anchor.dx,-anchor.dy);
        canvas.clipRect(rect,doAntiAlias:false);
        if (glow>.001 && layout.glow!=null) {
          canvas.saveLayer(rect,Paint()..color=Colors.white.withValues(alpha:(glow*.45).clamp(0.0,1.0).toDouble()));
          layout.glow!.paint(canvas,Offset.zero);
          canvas.restore();
        }
        canvas.drawPicture(picture);
        canvas.restore();
      }
    } finally {
      picture.dispose();
    }
  }

  /// Render the color sweep, then mask the entire color layer once with the
  /// original shaped paragraph. No glyph can be drawn twice at a boundary.
  void _paintText(Canvas canvas,Duration t,double motion){
    final l=layout;
    var total=0.0,sung=0.0;
    for(var k=0;k<words.length;k++){
      final width=l.boxes[k].fold<double>(0,(n,b)=>n+b.right-b.left);
      total+=width;
      sung+=width*progress(words[k],t);
    }
    final fraction=total>0?(sung/total).clamp(0.0,1.0).toDouble():0.0;
    final glow=l.glow;
    if(glow!=null&&fraction>0&&!has('scale')&&!has('emphasis')&&!has('adaptive')){
      final amount=(.22*LyricsMotion.smoothstep(fraction)+.30*motion)*strength;
      if(amount>.001){
        canvas.saveLayer(l.inkBounds.inflate(l.fontSize*.7),
          Paint()..color=Colors.white.withValues(alpha:amount.clamp(0.0,1.0).toDouble()));
        glow.paint(canvas,Offset.zero);
        canvas.restore();
      }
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

  ui.Picture _record(){
    final recorder=ui.PictureRecorder();
    _paintText(Canvas(recorder),layout.finishAt,0);
    return recorder.endRecording();
  }
  @override
  bool shouldRepaint(KaraokePainter old)=>!identical(old.layout,layout)||
    old.words!=words||old.options?.signature!=options?.signature;
}
