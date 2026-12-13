import 'package:cave_player/ui/library_home_sections.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('home defaults preserve original sections and include new ones', () {
    final p = HomeSections.read({});
    expect(p.order, HomeSections.labels.keys.toList());
    expect(p.hidden,isEmpty);
  });
  test('home order ignores unknown and duplicate ids and round trips', () {
    final view = <String,String>{
      'home.sections.order':'daily,unknown,daily,recent',
      'home.sections.hidden':'artists,unknown',
      'unrelated':'keep',
    };
    final p = HomeSections.read(view);
    expect(p.order.take(2),['daily','recent']);
    expect(p.order.toSet(),HomeSections.labels.keys.toSet());
    expect(p.order.length,HomeSections.labels.length);
    expect(p.hidden,{'artists'});
    p.write(view);
    final restored = HomeSections.read(view);
    expect(restored.order,p.order);
    expect(restored.hidden,p.hidden);
    expect(view['unrelated'],'keep');
  });
}
