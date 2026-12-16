import 'package:flutter/material.dart';

/// Stored in the existing personal view settings. Unknown IDs are ignored;
/// newly introduced sections are appended and default to visible.
class HomeSections {
  static const labels = <String,String>{
    'listened':'Недавно слушали',
    'recent':'Недавно добавленное',
    'friends':'Загрузки друзей',
    'heavy':'Часто слушаете',
    'rediscover':'Давно не слушали',
    'daily':'Подборка дня',
    'artists':'Исполнители',
    'short':'Синглы и EP',
  };
  final List<String> order;
  final Set<String> hidden;
  HomeSections(this.order, this.hidden);

  factory HomeSections.read(Map<String,String> view) {
    final ids = <String>{};
    final order = [
      for(final id in (view['home.sections.order'] ?? '').split(','))
        if(labels.containsKey(id) && ids.add(id)) id,
      for(final id in labels.keys) if(ids.add(id)) id,
    ];
    return HomeSections(order, {
      for(final id in (view['home.sections.hidden'] ?? '').split(','))
        if(labels.containsKey(id)) id,
    });
  }

  void write(Map<String,String> view) {
    view['home.sections.order'] = order.join(',');
    view['home.sections.hidden'] = hidden.join(',');
  }
}

class HomeSectionsDialog extends StatefulWidget {
  const HomeSectionsDialog({super.key, required this.initial});
  final HomeSections initial;
  @override
  State<HomeSectionsDialog> createState() => _HomeSectionsDialogState();
}
class _HomeSectionsDialogState extends State<HomeSectionsDialog> {
  late List<String> _order = List.of(widget.initial.order);
  late Set<String> _hidden = {...widget.initial.hidden};
  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: const Color(0xfa202029), title: const Text('Настроить главную'),
    content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        const Text('Выберите секции и их порядок. Пустые подборки скрываются автоматически.'),
        const SizedBox(height: 12),
        ReorderableListView.builder(shrinkWrap:true, primary:false, physics:const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles:false, itemCount:_order.length,itemBuilder:(_,i)=>_entry(i),
          onReorder:(from,to)=>setState((){final item=_order.removeAt(from);_order.insert(to>from?to-1:to,item);})),
      ],
    ))),
    actions: [
      TextButton(onPressed: () => setState(() {
        _order = HomeSections.labels.keys.toList(); _hidden.clear();
      }), child: const Text('Сбросить')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
      FilledButton(onPressed: () => Navigator.pop(context,HomeSections(_order,_hidden)), child: const Text('Сохранить')),
    ],
  );
  Widget _entry(int i) {
    final id = _order[i];
    return Row(key: ValueKey(id), children: [
      Expanded(child: CheckboxListTile(
        dense: true, contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading,
        title: Text(HomeSections.labels[id]!), value: !_hidden.contains(id),
        onChanged: (v) => setState(() { if(v==true) {_hidden.remove(id);} else {_hidden.add(id);} }),
      )),
      ReorderableDragStartListener(index:i,child:const MouseRegion(cursor:SystemMouseCursors.grab,
        child:Padding(padding:EdgeInsets.all(10),child:Icon(Icons.drag_handle_rounded)))),
    ]);
  }
}
