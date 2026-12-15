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
  final TextPainter dim;
  final List<List<ui.TextBox>> boxes;
  final Map<int,List<AdaptiveGlyph>> adaptive;
  final Map<AdaptiveGlyph,List<ui.TextBox>> glyphBoxes;
  final List<(Duration,Duration,List<ui.TextBox>)> wordGroups;
  final double width,height,fontSize,edgeWidth;
  final Rect inkBounds;
  final Duration finishAt;
  final bool right;
  ui.Picture? finished;
  KaraokeLayout._(this.text,this.dim,this.boxes,this.adaptive,this.glyphBoxes,this.wordGroups,this.width,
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
    final dim=make(style.copyWith(color:const Color(0x59FFFFFF)));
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
    // The provider may timestamp syllables, not complete words. Group
    // adjacent timed segments into lexical words for non-adaptive effects.
    final wordGroups = <(Duration,Duration,List<ui.TextBox>)>[];
    for (final m in RegExp(r'\S+').allMatches(value)) {
      final timed = words.where((w) => w.from < m.end && w.to > m.start).toList();
      if (timed.isEmpty) continue;
      final start = timed.map((w) => w.start).reduce((a,b) => a < b ? a : b);
      final end = timed.map((w) => w.end).reduce((a,b) => a > b ? a : b);
      if (end <= start) continue;
      wordGroups.add((start,end,text.getBoxesForSelection(
        TextSelection(baseOffset:m.start,extentOffset:m.end))));
    }
    Rect? ink;
    for(final b in text.getBoxesForSelection(TextSelection(baseOffset:0,extentOffset:value.length))){
      final r=b.toRect();
      ink=ink==null?r:ink.expandToInclude(r);
    }
    final settle=plan.isEmpty||tuning==null?Duration.zero:Duration(milliseconds:tuning.release.round());
    return KaraokeLayout._(text,dim,boxes,plan,glyphBoxes,wordGroups,width,text.height,fontSize,
      fontSize*(tuning == null ? 0.45 :tuning.get('edge')/100),
      ink??Rect.fromLTWH(0,0,width,text.height),end+settle,right);
  }

  void dispose(){
    text.dispose();
    dim.dispose();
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
  double get adaptiveGlow=>has('adaptive')?options!.tuning.get('glow'):70;
  double progress(KWord w,Duration t){
    final us=(w.end-w.start).inMicroseconds;
    return us<=0?(t>=w.start?1.0:0.0):
      ((t-w.start).inMicroseconds/us).clamp(0.0,1.0).toDouble();
  }

  /// Source rectangles of the local transforms; exposed for regression tests.
  List<(Rect,double,double,double)> motionRegionsAt(Duration t) {
    final regions = <(Rect,double,double,double)>[];
    final adaptive = has('adaptive');
    final tuning = options?.tuning;
    final wave = has('rhythm') ?
      math.sin(t.inMicroseconds/1000000*2*math.pi*1.2)*
      (options?.waveAmplitude??2)*strength*waveEnergy().clamp(0.0,1.0) : 0.0;
    void add(List<ui.TextBox> boxes,double envelope,double gate,bool longNote) {
      final motion = envelope * strength;
      final requested = adaptive ? tuning!.get('scale') / 100 : .08;
      final scale = has('scale') ? 1 + requested * motion : 1.0;
      final liftFactor = adaptive ? tuning!.get('lift') / 100 : .06;
      final lift = (has('emphasis') && longNote ? -layout.fontSize * liftFactor * motion : 0.0) + wave * gate;
      final glow = has('glow') ? (adaptive ? motion : gate * strength) : 0.0;
      if ((scale-1).abs()<.001 && lift.abs()<.05 && glow<.001) return;
      for (final b in boxes) {
        final r = b.toRect();
        // Selection rectangles may coincide on a ligature. Do not duplicate it.
        if (!r.isEmpty && !regions.any((existing) => existing.$1.overlaps(r))) {
          regions.add((r,scale,lift,glow));
        }
      }
    }
    if (!adaptive) {
      for (final (start,end,boxes) in layout.wordGroups) {
        final ms=(end-start).inMicroseconds/1000;
        final gate=LyricsMotion.wordGate((t-start).inMicroseconds/1000,ms);
        add(boxes,gate*(.35+.65*(ms/650).clamp(0.0,1.0)),gate,ms>=650);
      }
    } else {
      for (var k=0;k<words.length;k++) {
        final w=words[k], ms=(w.end-w.start).inMicroseconds/1000;
        final gate=LyricsMotion.wordGate((t-w.start).inMicroseconds/1000,ms);
        for (final glyph in layout.adaptive[k]??const <AdaptiveGlyph>[]) {
          add(layout.glyphBoxes[glyph]??const <ui.TextBox>[],
            glyph.envelopeAt(t,tuning!)*tuning.strength(glyph.groupMs),gate,true);
        }
      }
    }
    return regions;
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
    final regions = motionRegionsAt(t);
    if (regions.isEmpty) {
      _paintText(canvas,t);
      return;
    }
    // Record the shaped color sweep once. Draw the rest in place, then
    // transform only the active regions; never transform the whole line.
    final rec=ui.PictureRecorder();
    _paintText(Canvas(rec),t);
    final picture=rec.endRecording();
    try {
      canvas.save();
      for (final region in regions) {
        canvas.clipRect(region.$1,clipOp:ui.ClipOp.difference,doAntiAlias:false);
      }
      canvas.drawPicture(picture);
      canvas.restore();
      for (final (rect,scale,lift,glow) in regions) {
        final anchor=rect.center;
        canvas.save();
        canvas.translate(anchor.dx,anchor.dy+lift);
        canvas.scale(scale);
        canvas.translate(-anchor.dx,-anchor.dy);
        if (glow>.001) {
          final sigma=math.max(1.0,layout.fontSize*.13);
          final amount=(glow*.45*(adaptiveGlow/100)).clamp(0.0,1.0).toDouble();
          // Blur the isolated source region outside its clip so the glow
          // has soft edges, rather than a rectangular cut at the word.
          canvas.saveLayer(rect.inflate(sigma*3),Paint()
            ..color=Colors.white.withValues(alpha:amount)
            ..imageFilter=ui.ImageFilter.blur(sigmaX:sigma,sigmaY:sigma));
          canvas.save();
          canvas.clipRect(rect,doAntiAlias:false);
          layout.text.paint(canvas,Offset.zero);
          canvas.restore();
          canvas.restore();
        }
        canvas.clipRect(rect,doAntiAlias:false);
        canvas.drawPicture(picture);
        canvas.restore();
      }
    } finally {
      picture.dispose();
    }
  }

  /// Paint the dim paragraph once. Completed words use one combined clip;
  /// only the moving soft edge needs an alpha layer, bounded to its word.
  void _paintText(Canvas canvas,Duration t){
    final l=layout;
    l.dim.paint(canvas,Offset.zero);
    final completed=Path();
    var hasCompleted=false;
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
          completed.addRect(area);
          hasCompleted=true;
        }else if(fade<=0){
          final w=local.clamp(0.0,width).toDouble();
          completed.addRect(Rect.fromLTRB(rtl?r.right-w:r.left,area.top,
            rtl?r.right:r.left+w,area.bottom));
          hasCompleted=true;
        }else{
          final x=rtl?r.right-local:r.left+local;
          final shader=ui.Gradient.linear(Offset(x+(rtl?fade:-fade),0),Offset(x,0),
            const [Colors.white,Color(0xD7FFFFFF),Color(0x80FFFFFF),Color(0x28FFFFFF),Color(0x00FFFFFF)],
            const [0,.25,.5,.75,1]);
          canvas.save();
          canvas.clipRect(area,doAntiAlias:false);
          canvas.saveLayer(area,Paint());
          l.text.paint(canvas,Offset.zero);
          canvas.drawRect(area,Paint()..shader=shader..blendMode=BlendMode.dstIn);
          canvas.restore();
          canvas.restore();
        }
      }
    }
    if(hasCompleted){
      canvas.save();
      canvas.clipPath(completed,doAntiAlias:false);
      l.text.paint(canvas,Offset.zero);
      canvas.restore();
    }
  }

  ui.Picture _record(){
    final recorder=ui.PictureRecorder();
    _paintText(Canvas(recorder),layout.finishAt);
    return recorder.endRecording();
  }
  @override
  bool shouldRepaint(KaraokePainter old)=>!identical(old.layout,layout)||
    old.words!=words||old.options?.signature!=options?.signature;
}
