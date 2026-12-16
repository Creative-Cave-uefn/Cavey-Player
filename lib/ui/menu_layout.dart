import 'dart:async';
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
  List<List<String>> get groups => [top, main, hidden];

  bool canMove(String id, int group) => actionsMap.containsKey(id) &&
      group >= 0 && group < groups.length &&
      (group != 0 || top.length < 5 || top.contains(id));

  /// Drop before [at] in the destination (or at its end). The action has
  /// exactly one home, even when reordering within a full quick-action bar.
  bool move(String id, int group, int at) {
    if (!canMove(id, group)) return false;
    final destination = groups[group];
    final old = destination.indexOf(id);
    if (old >= 0 && old < at) at--;
    for (final list in groups) {
      list.remove(id);
    }
    destination.insert(at.clamp(0, destination.length).toInt(), id);
    return true;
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

Widget _quickDivider() => const Padding(
  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
  child: Divider(height: 1, color: C.divider),
);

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
    if (quick.isNotEmpty && (prefs.main.any(entries.containsKey) || hidden.isNotEmpty))
      MenuBlock(_quickDivider()),
    for(final k in [if(!prefs.bar)...prefs.top,...prefs.main])if(entries.containsKey(k))line(k),
    if(hidden.isNotEmpty)MenuBlock(branch('Скрыто',hidden))
  ];
}

/// Inline settings: the preview itself is the drag-and-drop editor. Hidden
/// actions keep their existing meaning (available in the "Скрыто" submenu).
class MenuLayoutSettings extends StatefulWidget {
  const MenuLayoutSettings({super.key});

  @override
  State<MenuLayoutSettings> createState() => _MenuLayoutSettingsState();
}

class _MenuLayoutSettingsState extends State<MenuLayoutSettings> {
  MenuLayout? _layout;
  Timer? _dragScroll;
  ScrollPosition? _dragPosition;
  double _dragDelta = 0;

  // A full track menu is taller than a small window. Keep drag-and-drop
  // usable between the top bar and the bottom even when either is offscreen.
  void _trackDrag(DragUpdateDetails details) {
    final scroll = Scrollable.maybeOf(context);
    final box = scroll?.context.findRenderObject();
    if (scroll == null || box is! RenderBox || !box.hasSize) {
      _stopDragScroll();
      return;
    }
    final local = box.globalToLocal(details.globalPosition);
    const edge = 56.0;
    final step = local.dy < edge
        ? -((edge - local.dy) / edge).clamp(0.0, 1.0).toDouble() * 12
        : local.dy > box.size.height - edge
            ? ((local.dy - box.size.height + edge) / edge).clamp(0.0, 1.0).toDouble() * 12
            : 0.0;
    if (step == 0) {
      _stopDragScroll();
      return;
    }
    _dragPosition = scroll.position;
    _dragDelta = step;
    _dragScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      final pos = _dragPosition;
      if (!mounted || pos == null || !pos.hasContentDimensions || !pos.context.storageContext.mounted) {
        _stopDragScroll();
        return;
      }
      final next = (pos.pixels + _dragDelta).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
      if (next != pos.pixels) pos.jumpTo(next);
    });
  }

  void _stopDragScroll() {
    _dragScroll?.cancel();
    _dragScroll = null;
    _dragPosition = null;
  }

  @override
  void dispose() {
    _stopDragScroll();
    super.dispose();
  }

  void _save() {
    final app = Services.of(context);
    setState(() {});
    app.settings.view.addAll(_layout!.values);
    app.lib.viewChanged();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _layout ??= MenuLayout(Services.of(context).settings.view);
    final groups = prefs.groups;

    Widget drag(String id, Widget child) => Draggable<String>(
      data: id,
      maxSimultaneousDrags: 1,
      onDragUpdate: _trackDrag,
      onDragEnd: (_) => _stopDragScroll(),
      onDragCompleted: _stopDragScroll,
      onDraggableCanceled: (_, __) => _stopDragScroll(),
      feedback: Material(
        color: C.panelRaised,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            actionIcon(id), const SizedBox(width: 8), Text(actionsMap[id]!.$1),
          ]),
        ),
      ),
      childWhenDragging: Opacity(opacity: .32, child: child),
      child: MouseRegion(cursor: SystemMouseCursors.grab, child: child),
    );

    Widget target(int group, int at, Widget child, {bool horizontal = false}) =>
        DragTarget<String>(
          onWillAcceptWithDetails: (d) => prefs.canMove(d.data, group),
          onAcceptWithDetails: (d) {
            _stopDragScroll();
            if (prefs.move(d.data, group, at)) _save();
          },
          builder: (_, candidates, __) {
            final color = candidates.isEmpty ? Colors.transparent : C.accent;
            final edge = BorderSide(color: color, width: 2);
            return Container(
              decoration: BoxDecoration(
                color: candidates.isEmpty ? null : C.accent.withValues(alpha: .10),
                border: horizontal ? Border(left: edge) : Border(top: edge),
              ),
              child: child,
            );
          },
        );

    Widget row(String id, {bool available = false}) => Padding(
      padding: EdgeInsets.symmetric(horizontal: available ? 8 : 10, vertical: prefs.win ? 5 : 8),
      child: Row(children: [
        if (prefs.icons || available) ...[actionIcon(id), const SizedBox(width: 10)],
        Expanded(child: Text(actionsMap[id]!.$1,
          style: TextStyle(color: id == 'delete' ? C.danger : C.text, fontSize: 14))),
        if (available) const Icon(Icons.drag_handle_rounded, size: 16, color: C.faint),
      ]),
    );

    Widget end(int group, String label) => target(group, groups[group].length,
      Container(
        alignment: Alignment.center,
        constraints: const BoxConstraints(minHeight: 34),
        margin: const EdgeInsets.all(4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(8)),
        child: Text(label, textAlign: TextAlign.center, style: const TextStyle(color: C.faint, fontSize: 12)),
      ),
    );

    final preview = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Предварительный просмотр', style: display(18)),
      const SizedBox(height: 8),
      GlassPanel(
        radius: prefs.win ? 9 : 16,
        tint: prefs.win ? const Color(0xed262629) : C.glassLight,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Material(type: MaterialType.transparency, child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (prefs.bar) ...[
              Wrap(alignment: WrapAlignment.spaceEvenly, crossAxisAlignment: WrapCrossAlignment.center, children: [
                for (var i = 0; i < prefs.top.length; i++)
                  target(0, i, drag(prefs.top[i], Tooltip(
                    message: actionsMap[prefs.top[i]]!.$1,
                    child: SizedBox(width: 36, height: 36, child: Center(child: actionIcon(prefs.top[i]))),
                  )), horizontal: true),
                target(0, prefs.top.length, const SizedBox(width: 20, height: 36,
                  child: Icon(Icons.add_rounded, size: 16, color: C.faint)), horizontal: true),
              ]),
              _quickDivider(),
            ] else ...[
              for (var i = 0; i < prefs.top.length; i++)
                target(0, i, drag(prefs.top[i], row(prefs.top[i]))),
              end(0, 'Быстрые действия (панель выключена)'),
            ],
            for (var i = 0; i < prefs.main.length; i++)
              target(1, i, drag(prefs.main[i], row(prefs.main[i]))),
            end(1, 'Добавить действие сюда'),
            if (prefs.hidden.isNotEmpty)
              const Padding(padding: EdgeInsets.all(10), child: Row(children: [
                Expanded(child: Text('Скрыто')), Icon(Icons.chevron_right_rounded, size: 16),
              ])),
          ],
        )),
      ),
      const SizedBox(height: 8),
      const Text('Пункты предпросмотра не выполняют действия. Некоторые действия доступны только в подходящем списке треков.', style: TextStyle(color: C.faint, fontSize: 12)),
    ]);
    final available = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Доступные действия', style: display(18)),
      const SizedBox(height: 8),
      const Text('Убраны из основного меню и доступны в подменю «Скрыто».',
        style: TextStyle(color: C.muted, fontSize: 13)),
      const SizedBox(height: 8),
      Container(
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(16)),
        padding: const EdgeInsets.all(8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < prefs.hidden.length; i++)
            target(2, i, drag(prefs.hidden[i], row(prefs.hidden[i], available: true))),
          end(2, 'Перетащите сюда, чтобы убрать из меню'),
        ]),
      ),
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text('Контекстное меню', style: display(24))),
        TextButton.icon(
          onPressed: () { _layout = MenuLayout({}); _save(); },
          icon: const Icon(Icons.restart_alt_rounded, size: 18),
          label: const Text('Сбросить'),
        ),
      ]),
      const Text('Изменения сохраняются автоматически.', style: TextStyle(color: C.muted)),
      const SizedBox(height: 12),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Стиль Windows 11 для меню и списков'),
        value: prefs.win, onChanged: (v) { prefs.win = v; _save(); }),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Иконки действий'),
        value: prefs.icons, onChanged: (v) { prefs.icons = v; _save(); }),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Быстрые действия для треков'),
        value: prefs.bar, onChanged: (v) { prefs.bar = v; _save(); }),
      const SizedBox(height: 12),
      const Text('Перетаскивайте пункты внутри меню или между областями. На панели быстрых действий — до пяти кнопок.'),
      const SizedBox(height: 14),
      LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 610) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [preview, const SizedBox(height: 20), available]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 300, child: preview),
          const SizedBox(width: 20),
          Expanded(child: available),
        ]);
      }),
    ]);
  }
}
