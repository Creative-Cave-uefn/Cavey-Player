import 'package:flutter/material.dart';
import '../app.dart';
import 'theme.dart';
import 'glass_popup.dart';

const actionsMap=<String,(String,IconData)>{
 'like':('Любимое',Icons.favorite_border_rounded),'queue':('Добавить в очередь',Icons.playlist_add_rounded),
 'playlist':('Добавить в плейлист',Icons.add_rounded),'share':('Поделиться',Icons.share_outlined),
 'delete':('Удалить с диска',Icons.delete_outline_rounded),'wave':('Моя волна',Icons.waves_rounded),
 'tags':('Теги',Icons.sell_outlined),'remove':('Убрать из плейлиста',Icons.playlist_remove_rounded),
 'toplaylist':('Перейти в плейлист',Icons.queue_music_rounded),'album':('К альбому',Icons.album_outlined),
 'artist':('К исполнителю',Icons.person_outline_rounded),'copy':('Копировать название',Icons.copy_rounded),
 'plays':('Прослушивания',Icons.history_rounded),'select':('Выбрать',Icons.check_box_outlined),
 'export':('Скачать на устройство',Icons.download_rounded),'reveal':('Показать на устройстве',Icons.folder_open_rounded),
 'redownload':('Перекачать трек',Icons.refresh_rounded),'edit':('Изменить метаданные',Icons.edit_outlined),
 'hide':('Скрыть из библиотеки',Icons.visibility_off_outlined)
};
class MenuLayout {
  final List<String> top,main,hidden;
  bool icons,win,bar;
  MenuLayout(Map<String,String> v):
    top=(v['ctx.top']??'like,queue,playlist,share,delete').split(',').where(actionsMap.containsKey).toSet().take(5).toList(),
    main=[],hidden=[],icons=v['ctx.icons']!='0',win=v['ctx.win']=='1',bar=v['ctx.bar']!='0'{
    final rest=actionsMap.keys.toSet()..removeAll(top);
    for(final id in (v['ctx.hidden']??'').split(',')){if(rest.remove(id))hidden.add(id);}
    for(final id in (v['ctx.main']??'').split(',')){if(rest.remove(id))main.add(id);}
    main.addAll(rest);
  }
  Map<String,String> get values=>{'ctx.top':top.join(','),'ctx.main':main.join(','),'ctx.hidden':hidden.join(','),
    'ctx.icons':icons?'1':'0','ctx.win':win?'1':'0','ctx.bar':bar?'1':'0'};
}

class MenuBlock extends PopupMenuEntry<String>{
  final Widget content;
  const MenuBlock(this.content,{super.key});
  @override double get height=>40;
  @override bool represents(String? value)=>false;
  @override State<MenuBlock> createState()=>_BlockState();
}
class _BlockState extends State<MenuBlock>{
  @override Widget build(BuildContext context)=>widget.content;
}

Icon actionIcon(String k,{bool liked=false})=>Icon(k=='like'&&liked?Icons.favorite_rounded:actionsMap[k]!.$2,
 size:18,color:k=='delete'?C.danger:k=='like'&&liked?C.accent:C.text);

class BranchButton extends StatelessWidget{
  final Widget child;
  final List<PopupMenuEntry<String>> items;
  const BranchButton(this.child,this.items,{super.key});
  @override Widget build(BuildContext context)=>InkWell(onTap:()async{
    final box=context.findRenderObject() as RenderBox;
    final overlay=Overlay.of(context).context.findRenderObject() as RenderBox;
    final pt=box.localToGlobal(Offset.zero,ancestor:overlay);
    final rect=Rect.fromLTWH(pt.dx,pt.dy,box.size.width,box.size.height);
    final v=await showGlassMenu<String>(context:context,position:RelativeRect.fromRect(rect,Offset.zero&overlay.size),items:items,side:true);
    if(v!=null&&context.mounted)Navigator.pop(context,v);
  },child:child);
}

List<PopupMenuEntry<String>> arrangeMenu(BuildContext context,List<PopupMenuEntry<String>> raw,List<String> names,bool liked){
  final prefs=MenuLayout(Services.of(context).settings.view);
  final entries=<String,PopupMenuItem<String>>{
    for(final item in raw.whereType<PopupMenuItem<String>>())if(item.value!=null)item.value!.split(':').first:item,
  };
  final artists=[for(var i=0;i<names.length;i++)PopupMenuItem<String>(value:'artist:$i',child:Text(names[i]))];
  if(names.length>1)entries['artist']=const PopupMenuItem(value:'artist',child:Text('К исполнителю'));
  Widget branch(String title,List<PopupMenuEntry<String>> items,{String? id})=>BranchButton(
    Padding(padding:const EdgeInsets.symmetric(horizontal:18,vertical:8),child:Row(children:[
      if(id!=null&&prefs.icons)...[actionIcon(id),const SizedBox(width:10)],Expanded(child:Text(title,style:const TextStyle(color:C.text,fontSize:14))),const Icon(Icons.chevron_right_rounded,size:16)
    ])),items);
  PopupMenuEntry<String> line(String id){
    final item=entries[id]!;
    if(id=='artist'&&names.length>1)return MenuBlock(branch('К исполнителю',artists,id:id));
    return PopupMenuItem(value:item.value,child:Row(children:[
      if(prefs.icons)...[actionIcon(id,liked:liked),const SizedBox(width:10)],Flexible(child:item.child!)
    ]));
  }
  final quick=prefs.bar?prefs.top.where(entries.containsKey).toList():<String>[];
  final hidden=prefs.hidden.where(entries.containsKey).map(line).toList();
  return [
    if(quick.isNotEmpty)MenuBlock(Row(mainAxisAlignment:MainAxisAlignment.spaceEvenly,children:[
      for(final k in quick)Builder(builder:(ctx){
        final label=entries[k]!.child;
        final icon=actionIcon(k,liked:liked);
        if(k=='artist'&&names.length>1)return BranchButton(Padding(padding:const EdgeInsets.all(10),child:icon),artists);
        return IconButton(constraints:const BoxConstraints.tightFor(width:36,height:36),padding:EdgeInsets.zero,tooltip:(label is Text?label.data:null)??actionsMap[k]!.$1,icon:icon,
          onPressed:()=>Navigator.pop(ctx,entries[k]!.value));
      })
    ])),
    for(final k in [if(!prefs.bar)...prefs.top,...prefs.main])if(entries.containsKey(k))line(k),
    if(hidden.isNotEmpty)MenuBlock(branch('Скрыто',hidden))
  ];
}

Future<void> editMenuLayout(BuildContext context)async{
  final app=Services.of(context);
  var prefs=MenuLayout(app.settings.view);
  final result=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(_,update){
    final groups=[prefs.top,prefs.main,prefs.hidden];
    Widget zone(int i,int at,Widget child)=>DragTarget<String>(
      onWillAcceptWithDetails:(d)=>i!=0||prefs.top.length<5||prefs.top.contains(d.data),
      onAcceptWithDetails:(d)=>update((){
        final old=groups[i].indexOf(d.data);
        for(final g in groups){g.remove(d.data);}
        groups[i].insert(old>=0&&old<at?at-1:at,d.data);
      }),
      builder:(_,c,__)=>Container(decoration:BoxDecoration(border:Border(top:BorderSide(color:c.isEmpty?Colors.transparent:C.accent,width:2))),child:child));
    return AlertDialog(backgroundColor:const Color(0xfa202029),title:const Text('Контекстное меню'),content:SizedBox(width:700,height:560,child:ListView(children:[
      SwitchListTile(title:const Text('Стиль Windows 11 для меню и списков'),value:prefs.win,onChanged:(v)=>update(()=>prefs.win=v)),
      SwitchListTile(title:const Text('Иконки действий'),value:prefs.icons,onChanged:(v)=>update(()=>prefs.icons=v)),
      SwitchListTile(title:const Text('Быстрые действия для треков'),value:prefs.bar,onChanged:(v)=>update(()=>prefs.bar=v)),
      const Text('Перетаскивайте действия за ручку. На панели до пяти кнопок.'),
      const SizedBox(height:10),
      Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Expanded(child:SizedBox(height:350,child:ListView(children:[
          for(var i=0;i<3;i++)...[
            Padding(padding:const EdgeInsets.all(8),child:Text(['Быстрые действия','Основное меню','Скрыто'][i],style:display(15))),
            for(final k in groups[i])zone(i,groups[i].indexOf(k),ListTile(dense:true,leading:actionIcon(k),title:Text(actionsMap[k]!.$1),
              trailing:Draggable<String>(data:k,feedback:Material(color:C.raised,child:Padding(padding:const EdgeInsets.all(10),child:Text(actionsMap[k]!.$1))),
                child:const Icon(Icons.drag_handle_rounded)))),
            zone(i,groups[i].length,const SizedBox(height:30,child:Center(child:Text('Переместить сюда',style:TextStyle(color:C.muted,fontSize:12)))))
          ]
        ]))),
        const SizedBox(width:14),
        Expanded(child:GlassPanel(radius:prefs.win?9:16,tint:prefs.win?const Color(0xee252525):C.glassLight,padding:const EdgeInsets.all(12),
          child:Column(children:[
            if(prefs.bar)Wrap(spacing:18,children:[for(final k in prefs.top)actionIcon(k)]),
            for(final k in [if(!prefs.bar)...prefs.top,...prefs.main])Padding(padding:EdgeInsets.symmetric(vertical:prefs.win?4:7),child:Row(children:[
              if(prefs.icons)...[actionIcon(k),const SizedBox(width:10)],Expanded(child:Text(actionsMap[k]!.$1))])),
            if(prefs.hidden.isNotEmpty)const Text('Скрыто   ›')
          ])))
      ])
    ])),actions:[TextButton(onPressed:()=>update(()=>prefs=MenuLayout({})),child:const Text('Сбросить')),
      TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Отмена')),
      FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Сохранить'))]);
  }));
  if(result==true){app.settings.view.addAll(prefs.values);app.lib.viewChanged();}
}
